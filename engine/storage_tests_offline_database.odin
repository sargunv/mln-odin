#+test
#+private file
package mln_engine

// feature: sqlite-cache
@(require) import "base:runtime"
// feature: sqlite-cache
@(require) import "core:fmt"
// feature: sqlite-cache
@(require) import "core:math"
// feature: sqlite-cache
@(require) import "core:os"
// feature: sqlite-cache
@(require) import "core:slice"
// feature: sqlite-cache
@(require) import "core:strings"
// feature: sqlite-cache
@(require) import "core:sync"
// feature: sqlite-cache
@(require) import "core:sys/posix"
// feature: sqlite-cache
@(require) import win32 "core:sys/windows"
// feature: sqlite-cache
@(require) import "core:testing"
// feature: sqlite-cache
@(require) import "core:thread"
// feature: sqlite-cache
@(require) import mln_style "mln:style"
// feature: sqlite-cache
@(require) import "mln:support"
// feature: sqlite-cache
@(require) import "mln:support/testkit"
// feature: sqlite-cache
@(require) import geo_types "mln:third_party/geo_types"
// feature: sqlite-cache
@(require) import rusqlite "mln:third_party/rusqlite"
// feature: sqlite-cache
@(require) import mln_wire "mln:wire"

// The offline database: its schema and migrations, what it stores and
// returns, the ambient cache's limit and eviction, the regions' lifecycle,
// merging, and the batched writes of cache hits' `accessed` times.
//
// The resources, responses and definitions that the helpers make live in temp
// memory, and so do the copies that `get` and `stored_data` read; the databases
// and the regions are from `context.allocator`, so that a test sees their
// leaks.

// The helpers whose names other files declare for the package are outside the
// `when` below, where Odin rejects them.

// In temp memory.
style :: proc(url: string) -> Resource {
	return resource_style(url, context.temp_allocator)
}

// In temp memory.
tile :: proc(url: string, x, y: u32, z: u8) -> Resource {
	return resource_tile(url, 1.0, x, y, z, tile_addressing_from_scheme(.Xyz), .Mvt, .All, context.temp_allocator)
}

// In temp memory.
bytes_ :: proc(s: string) -> Data {
	return mln_wire.shared_bytes_create(
		slice.clone_to_dynamic(transmute([]u8)s, context.temp_allocator),
		context.temp_allocator,
	)
}

with_data :: proc(data: Data) -> Response {
	return response_ok(data, context.temp_allocator)
}

no_content :: proc() -> Response {
	return response_no_content(context.temp_allocator)
}

// A location, whose coordinates must be valid.
lat_lng :: proc(lat, lon: f64) -> mln_style.Lat_Lng {
	location, err := mln_style.lat_lng_make(lat, lon)
	assert(err == nil)
	return location
}

// In temp memory.
pyramid :: proc(min_zoom, max_zoom: f64, include_ideographs: bool) -> Offline_Region_Definition {
	bounds := mln_style.lat_lng_bounds_hull(lat_lng(1.0, 2.0), lat_lng(3.0, 4.0))
	definition, err := offline_tile_pyramid_region_definition_make(
		"https://example.com/style",
		bounds,
		min_zoom,
		max_zoom,
		2.0,
		include_ideographs,
		context.temp_allocator,
	)
	assert(err == nil)
	return definition
}

// In temp memory.
world :: proc() -> Offline_Region_Definition {
	definition, err := offline_tile_pyramid_region_definition_make(
		"",
		mln_style.LAT_LNG_BOUNDS_WORLD,
		0.0,
		math.INF_F64,
		1.0,
		true,
		context.temp_allocator,
	)
	assert(err == nil)
	return definition
}

// The time `secs` seconds after the epoch.
at :: proc(secs: i64) -> Maybe(Timestamp) {
	return Timestamp(secs)
}

// Checks that `data` holds the bytes of `want`.
expect_data :: proc(t: ^testing.T, data: Data, want: string, loc := #caller_location) {
	if testing.expect(t, data != nil, "no data", loc = loc) {
		testing.expect_value(t, string(data.bytes[:]), want, loc = loc)
	}
}

// Whether `caching` is fresh now.
is_fresh :: proc(caching: Caching) -> bool {
	caching := caching
	return caching_is_fresh(&caching, now())
}

is_usable :: proc(caching: Caching) -> bool {
	caching := caching
	return caching_is_usable(&caching, now())
}

when HAS_CACHE_DATABASE {
	// Fails the test with the error's text.
	expect_ok :: proc(t: ^testing.T, err: Database_Error, loc := #caller_location) -> bool {
		return testing.expectf(t, err == nil, "%s", error_text(err), loc = loc)
	}

	// In temp memory.
	error_text :: proc(err: Database_Error) -> string {
		b := strings.builder_make(context.temp_allocator)
		database_error_format(&b, err)
		return strings.to_string(b)
	}

	put :: proc(db: ^Offline_Database, resource: Resource, response: Response) -> (inserted: bool, size: u64) {
		resource, response := resource, response
		return offline_database_put(db, &resource, &response)
	}

	// Puts `response`, and checks what the database says of it.
	expect_put :: proc(
		t: ^testing.T,
		db: ^Offline_Database,
		resource: Resource,
		response: Response,
		inserted: bool,
		size: u64,
		loc := #caller_location,
	) {
		got_inserted, got_size := put(db, resource, response)
		testing.expectf(t, got_inserted == inserted, "inserted: %v: %s", got_inserted, resource.url, loc = loc)
		testing.expectf(t, got_size == size, "size: %d: %s", got_size, resource.url, loc = loc)
	}

	// The response is in temp memory.
	get :: proc(db: ^Offline_Database, resource: Resource) -> (response: Response, ok: bool) {
		resource := resource
		return offline_database_get(db, &resource, context.temp_allocator)
	}

	has :: proc(db: ^Offline_Database, resource: Resource) -> bool {
		_, ok := get(db, resource)
		return ok
	}

	// Fails the test without a stored copy. In temp memory.
	get_stored :: proc(t: ^testing.T, db: ^Offline_Database, resource: Resource, loc := #caller_location) -> Response {
		response, ok := get(db, resource)
		testing.expectf(t, ok, "not stored: %s", resource.url, loc = loc)
		return response
	}

	// In temp memory. The copy it reads is from `context.allocator`.
	stored_data :: proc(db: ^Offline_Database, resource: Resource) -> (data: string, ok: bool) {
		resource := resource
		response := offline_database_get(db, &resource) or_return
		defer response_destroy(&response)
		stored := response_data(&response)
		if stored == nil {
			return "", false
		}
		return strings.clone(string(stored.bytes[:]), context.temp_allocator), true
	}

	// Checks that the stored copy's data is `want`.
	expect_stored :: proc(
		t: ^testing.T,
		db: ^Offline_Database,
		resource: Resource,
		want: string,
		loc := #caller_location,
	) {
		data, ok := stored_data(db, resource)
		if testing.expectf(t, ok, "not stored: %s", resource.url, loc = loc) {
			testing.expect_value(t, data, want, loc = loc)
		}
	}

	// The caller owns the region.
	region :: proc(
		t: ^testing.T,
		db: ^Offline_Database,
		definition: Offline_Region_Definition,
		loc := #caller_location,
	) -> Offline_Region {
		definition := definition
		region, err := offline_database_create_region(db, &definition, nil)
		expect_ok(t, err, loc)
		return region
	}

	put_region_resource :: proc(db: ^Offline_Database, region_id: i64, resource: Resource, response: Response) -> u64 {
		resource, response := resource, response
		return offline_database_put_region_resource(db, region_id, &resource, &response)
	}

	completed_status :: proc(
		t: ^testing.T,
		db: ^Offline_Database,
		region_id: i64,
		loc := #caller_location,
	) -> Offline_Region_Status {
		status, err := offline_database_region_completed_status(db, region_id)
		expect_ok(t, err, loc)
		return status
	}

	// Checks that the database lists the regions `want`, in order.
	expect_regions :: proc(
		t: ^testing.T,
		db: ^Offline_Database,
		want: []^Offline_Region,
		case_ := "",
		loc := #caller_location,
	) {
		regions, err := offline_database_list_regions(db)
		defer offline_regions_destroy(&regions)
		expect_ok(t, err, loc)
		if testing.expectf(t, len(regions) == len(want), "%d regions: %s", len(regions), case_, loc = loc) {
			for &got, i in regions {
				testing.expectf(t, offline_region_equal(&got, want[i]), "region %d: %s", i, case_, loc = loc)
			}
		}
	}

	expect_region_count :: proc(
		t: ^testing.T,
		db: ^Offline_Database,
		count: int,
		message := "",
		loc := #caller_location,
	) {
		regions, err := offline_database_list_regions(db)
		defer offline_regions_destroy(&regions)
		expect_ok(t, err, loc)
		testing.expectf(t, len(regions) == count, "%d regions, not %d: %s", len(regions), count, message, loc = loc)
	}

	write_file :: proc(t: ^testing.T, path, text: string, loc := #caller_location) {
		err := os.write_entire_file(path, text)
		testing.expectf(t, err == nil, "write %s: %s", path, os.error_string(err), loc = loc)
	}

	// Copies the fixture database `name` to `path`.
	copy_fixture :: proc(t: ^testing.T, name, path: string, loc := #caller_location) {
		err := os.copy_file(path, fixture(fmt.tprintf("offline_database/%s", name)))
		testing.expectf(t, err == nil, "copy the fixture %s: %s", name, os.error_string(err), loc = loc)
	}

	// A copy of the fixture database `name`, which the test may change. The
	// caller owns the path.
	copy_of :: proc(t: ^testing.T, name: string, loc := #caller_location) -> Temp_Path {
		path := temp_path(name)
		copy_fixture(t, name, path.path, loc)
		return path
	}

	file_size :: proc(t: ^testing.T, path: string, loc := #caller_location) -> i64 {
		info, err := os.stat(path, context.temp_allocator)
		testing.expectf(t, err == nil, "the database file %s: %s", path, os.error_string(err), loc = loc)
		return info.size
	}

	// Fails the test with the error's text.
	expect_sqlite_ok :: proc(t: ^testing.T, err: rusqlite.Error, loc := #caller_location) -> bool {
		b := strings.builder_make(context.temp_allocator)
		rusqlite.error_format(&b, err)
		return testing.expectf(t, err == nil, "%s", strings.to_string(b), loc = loc)
	}

	sql :: proc(t: ^testing.T, path, sql: string, loc := #caller_location) {
		connection, err := rusqlite.connection_open(path)
		defer rusqlite.connection_destroy(&connection)
		if expect_sqlite_ok(t, err, loc) {
			expect_sqlite_ok(t, rusqlite.connection_execute_batch(&connection, sql), loc)
		}
	}

	// A string is in temp memory.
	query :: proc(t: ^testing.T, $T: typeid, path, sql: string, loc := #caller_location) -> (value: T) {
		connection, err := rusqlite.connection_open_with_flags(path, {.Read_Only})
		defer rusqlite.connection_destroy(&connection)
		if expect_sqlite_ok(t, err, loc) {
			value, err = rusqlite.connection_query_row(
				&connection,
				sql,
				proc(row: ^rusqlite.Row) -> (T, rusqlite.Error) {
					return rusqlite.row_get(row, T, 0, context.temp_allocator)
				},
			)
			expect_sqlite_ok(t, err, loc)
		}
		return value
	}

	// In temp memory.
	columns :: proc(t: ^testing.T, path, table: string, loc := #caller_location) -> []string {
		names := make([dynamic]string, context.temp_allocator)
		connection, err := rusqlite.connection_open_with_flags(path, {.Read_Only})
		defer rusqlite.connection_destroy(&connection)
		if !expect_sqlite_ok(t, err, loc) {
			return names[:]
		}
		statement, prepare_err := rusqlite.connection_prepare(&connection, fmt.tprintf("pragma table_info(%s)", table))
		defer rusqlite.statement_destroy(&statement)
		if !expect_sqlite_ok(t, prepare_err, loc) {
			return names[:]
		}
		rows, query_err := rusqlite.statement_query(&statement)
		defer rusqlite.rows_destroy(&rows)
		if !expect_sqlite_ok(t, query_err, loc) {
			return names[:]
		}
		for {
			row, next_err := rusqlite.rows_next(&rows)
			if !expect_sqlite_ok(t, next_err, loc) || row == nil {
				break
			}
			name, get_err := rusqlite.row_get(row, string, 1, context.temp_allocator)
			expect_sqlite_ok(t, get_err, loc)
			append(&names, name)
		}
		return names[:]
	}

	// Checks that the database at `path` has the current schema.
	assert_current_schema :: proc(t: ^testing.T, path, case_: string, loc := #caller_location) {
		expect_columns :: proc(t: ^testing.T, path, table, want, case_: string, loc := #caller_location) {
			got := strings.join(columns(t, path, table, loc), " ", context.temp_allocator)
			testing.expectf(t, got == want, "%s: %s: %s", table, got, case_, loc = loc)
		}
		version := query(t, i64, path, "pragma user_version", loc)
		testing.expectf(t, version == 6, "version %d: %s", version, case_, loc = loc)
		auto_vacuum := query(t, i64, path, "pragma auto_vacuum", loc)
		testing.expectf(t, auto_vacuum == 2, "incremental vacuum: %d: %s", auto_vacuum, case_, loc = loc)
		journal_mode := query(t, string, path, "pragma journal_mode", loc)
		testing.expectf(t, journal_mode == "delete", "journal mode %s: %s", journal_mode, case_, loc = loc)
		tiles := "id url_template pixel_ratio z x y expires modified etag data compressed accessed must_revalidate"
		expect_columns(t, path, "tiles", tiles, case_, loc)
		resources := "id url kind expires modified etag data compressed accessed must_revalidate"
		expect_columns(t, path, "resources", resources, case_, loc)
		indexes := size_indexes(t, path, loc)
		testing.expectf(t, indexes == "resources_size_1 tiles_size_1", "%s: %s", indexes, case_, loc = loc)
	}

	// The names of the indexes that the ambient cache's size is read from, in
	// the database at `path`. In temp memory.
	size_indexes :: proc(t: ^testing.T, path: string, loc := #caller_location) -> string {
		return query(
			t,
			string,
			path,
			"SELECT IFNULL(GROUP_CONCAT(name, ' '), '') FROM " +
			"(SELECT name FROM sqlite_master WHERE type = 'index' AND name GLOB '*_size*' ORDER BY name)",
			loc,
		)
	}

	// Checks that `db` stores and returns a style and a tile.
	assert_usable :: proc(t: ^testing.T, db: ^Offline_Database, loc := #caller_location) {
		for resource in ([]Resource{style("https://example.com/style"), tile("https://example.com/{z}/{x}/{y}", 0, 0, 0)}) {
			expect_put(t, db, resource, with_data(bytes_("first")), true, 5, loc)
			expect_stored(t, db, resource, "first", loc)
		}
	}
}

when HAS_CACHE_DATABASE {
	// What makes the file at `path` that a test's database opens.
	Setup :: struct {
		case_: string,
		setup: proc(t: ^testing.T, path: string),
	}

	@(test)
	storage__tests__offline_database__a_new_database_has_the_current_schema :: proc(t: ^testing.T) {
		testkit.begin(t)
		cases := [?]Setup {
			{"no file", proc(t: ^testing.T, path: string) {}},
			{
				"an empty file, as a runtime creates for its cache path",
				proc(t: ^testing.T, path: string) {write_file(t, path, "")},
			},
			{
				"a cache database of before regions",
				proc(t: ^testing.T, path: string) {sql(t, path, "PRAGMA user_version = 1")},
			},
		}
		for c in cases {
			path := temp_path("offline.db")
			defer temp_path_destroy(&path)
			c.setup(t, path.path)

			db := offline_database_make(path.path)
			assert_usable(t, &db)
			offline_database_destroy(&db)
			assert_current_schema(t, path.path, c.case_)
		}
	}

	@(test)
	storage__tests__offline_database__an_older_schema_migrates_and_keeps_working :: proc(t: ^testing.T) {
		testkit.begin(t)
		// v4 used `journal_mode = WAL`; no_auto_vacuum has version 6 without
		// incremental vacuum.
		for name in ([]string{"v2.db", "v3.db", "v4.db", "v5.db", "no_auto_vacuum.db"}) {
			path := copy_of(t, name)
			defer temp_path_destroy(&path)
			{
				db := offline_database_make(path.path)
				defer offline_database_destroy(&db)
				expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, 0))
				regions, err := offline_database_list_regions(&db)
				defer offline_regions_destroy(&regions)
				expect_ok(t, err)
				for &region in regions {
					expect_ok(t, offline_database_delete_region(&db, &region))
				}
				expect_regions(t, &db, {}, name)
			}
			assert_current_schema(t, path.path, name)
		}
	}

	@(test)
	storage__tests__offline_database__a_database_it_cannot_use_is_replaced :: proc(t: ^testing.T) {
		testkit.begin(t)
		cases := [?]Setup {
			{"not a database", proc(t: ^testing.T, path: string) {write_file(t, path, "this is an invalid file")}},
			{"corrupt", proc(t: ^testing.T, path: string) {copy_fixture(t, "corrupt-immediate.db", path)}},
			{"a newer schema", proc(t: ^testing.T, path: string) {copy_fixture(t, "v999.db", path)}},
		}
		for c in cases {
			path := temp_path("offline.db")
			defer temp_path_destroy(&path)
			c.setup(t, path.path)

			db := offline_database_make(path.path)
			expect_regions(t, &db, {}, c.case_)
			assert_usable(t, &db)
			offline_database_destroy(&db)
			assert_current_schema(t, path.path, c.case_)
		}
	}

	@(test)
	storage__tests__offline_database__a_database_found_corrupt_by_a_query_is_replaced :: proc(t: ^testing.T) {
		testkit.begin(t)
		// It opens without scanning tables, and fails its first read.
		path := copy_of(t, "corrupt-delayed.db")
		defer temp_path_destroy(&path)
		db := offline_database_make(path.path)
		defer offline_database_destroy(&db)
		// Opening a v6 database must not have scanned or replaced the corrupt file yet.
		count_tables :: proc(path: string) -> (count: i64, err: rusqlite.Error) {
			conn := rusqlite.connection_open_with_flags(path, {.Read_Only}) or_return
			defer rusqlite.connection_destroy(&conn)
			return rusqlite.connection_query_row(
				&conn,
				"SELECT COUNT(*) FROM sqlite_master",
				proc(row: ^rusqlite.Row) -> (i64, rusqlite.Error) {return rusqlite.row_get(row, i64, 0)},
			)
		}
		_, err := count_tables(path.path)
		testing.expect(t, err != nil, "corrupt-delayed.db was replaced during open instead of on first query")
		testing.expect(t, !has(&db, tile("https://example.com/{z}/{x}/{y}", 0, 0, 0)))
		assert_usable(t, &db)
		offline_database_destroy(&db)
		assert_current_schema(t, path.path, "replaced")
	}

	@(test)
	storage__tests__offline_database__a_stored_response_is_returned_and_replaced :: proc(t: ^testing.T) {
		testkit.begin(t)
		tile_data := Resource_Tile_Data {
			url_template = "http://example.com/",
			pixel_ratio  = 1,
			x            = 0,
			y            = 0,
			z            = 0,
			format       = .Mvt,
		}
		resources := [?]Resource {
			style("http://example.com/"),
			resource_with_tile_data(.Tile, "http://example.com/", tile_data, .All, context.temp_allocator),
			// A tile without its address is stored by its URL.
			resource_make(.Tile, "http://example.com/0/0/0.pbf", context.temp_allocator),
		}
		for resource in resources {
			db := offline_database_make(":memory:")
			defer offline_database_destroy(&db)
			expect_put(t, &db, resource, with_data(bytes_("first")), true, 5)
			expect_stored(t, &db, resource, "first")
			expect_put(t, &db, resource, with_data(bytes_("second")), false, 6)
			expect_stored(t, &db, resource, "second")

			put(&db, resource, no_content())
			stored, ok := get(&db, resource)
			testing.expect(t, ok, "the copy without content")
			testing.expectf(
				t,
				response_is_no_content(&stored) && response_data(&stored) == nil && !response_is_error(&stored),
				"%v %s",
				resource.kind,
				resource.url,
			)
		}
	}

	// A `{bbox}` tile's URL depends on the tile matrix set of the map's world,
	// so the same template and coordinates in two tile matrix sets, which cover
	// different areas, are two copies, in the ambient cache and in a region.
	@(test)
	storage__tests__offline_database__a_bbox_tile_is_stored_apart_in_each_tile_matrix_set :: proc(t: ^testing.T) {
		testkit.begin(t)
		bbox_in :: proc(tile_matrix_set: mln_style.Tile_Matrix_Set) -> Resource {
			addressing := Tile_Addressing {
				scheme          = .Xyz,
				tile_matrix_set = tile_matrix_set,
			}
			return resource_tile(
				"https://example.com/?bbox={bbox}",
				1.0,
				1,
				0,
				1,
				addressing,
				.Image,
				.All,
				context.temp_allocator,
			)
		}
		mercator := bbox_in(mln_style.TILE_MATRIX_SET_WEB_MERCATOR)
		identity := bbox_in(mln_style.Tile_Matrix_Set{mln_style.Crs_Point{-90.0, 90.0}, 180.0})

		{
			db := offline_database_make(":memory:")
			defer offline_database_destroy(&db)
			expect_put(t, &db, mercator, with_data(bytes_("mercator")), true, 8)
			expect_put(t, &db, identity, with_data(bytes_("identity")), true, 8)
			expect_stored(t, &db, mercator, "mercator")
			expect_stored(t, &db, identity, "identity")
		}

		db := offline_database_make(":memory:")
		defer offline_database_destroy(&db)
		in_region := region(t, &db, world())
		defer offline_region_destroy(&in_region)
		put_region_resource(&db, in_region.id, mercator, with_data(bytes_("mercator")))
		expect_stored(t, &db, mercator, "mercator")
		testing.expect(t, !has(&db, identity))
	}

	@(test)
	storage__tests__offline_database__what_must_not_be_cached_is_not_stored :: proc(t: ^testing.T) {
		testkit.begin(t)
		error :: proc(reason: Reason) -> Response {
			return response_error(resource_error_make(reason, ""), context.temp_allocator)
		}
		no_store := with_data(bytes_("data"))
		no_store.no_store = true
		tile_ := tile("http://example.com/{z}/{x}/{y}", 0, 0, 0)
		Case :: struct {
			case_:    string,
			response: Response,
		}
		for c in ([]Case{{"a connection error", error(.Connection)}, {"a server error", error(.Server)}, {"a tile that isn't found", response_absent_tile(context.temp_allocator)}, {"what the server forbids storing", no_store}}) {
			db := offline_database_make(":memory:")
			defer offline_database_destroy(&db)
			inserted, size := put(&db, tile_, c.response)
			testing.expectf(t, !inserted && size == 0, "%s", c.case_)
			testing.expectf(t, !has(&db, tile_), "%s", c.case_)
		}
	}

	@(test)
	storage__tests__offline_database__a_byte_range_has_a_cache_key_of_its_own :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			url:   string,
			range: Maybe([2]u64),
			key:   string,
		}
		cases := [?]Case {
			{"https://example.com/x.pmtiles", nil, "https://example.com/x.pmtiles"},
			{"https://example.com/x.pmtiles", [2]u64{0, 126}, "https://example.com/x.pmtiles?_mlnRange=0-126"},
			{
				"https://example.com/x.pmtiles?token=abc",
				[2]u64{200, 399},
				"https://example.com/x.pmtiles?token=abc&_mlnRange=200-399",
			},
		}
		for c in cases {
			resource := resource_make(.Source, c.url, context.temp_allocator)
			resource.data_range = c.range
			testing.expect_value(t, resource_url(&resource, context.temp_allocator), c.key)
		}
	}

	@(test)
	storage__tests__offline_database__put_reports_the_stored_size :: proc(t: ^testing.T) {
		testkit.begin(t)
		db := offline_database_make(":memory:")
		defer offline_database_destroy(&db)

		zeros := make([dynamic]u8, 1024, context.temp_allocator)
		compressible := with_data(mln_wire.shared_bytes_create(zeros, context.temp_allocator))
		_, size := put(&db, style("http://example.com/compressible"), compressible)
		testing.expectf(t, 0 < size && size < 1024, "stored compressed: %d", size)
		expect_stored(t, &db, style("http://example.com/compressible"), string(zeros[:]))

		_, size = put(
			&db,
			style("http://example.com/incompressible"),
			with_data(incompressible(1024, context.temp_allocator)),
		)
		testing.expect_value(t, size, 1024)
		_, size = put(&db, style("http://example.com/noContent"), no_content())
		testing.expect_value(t, size, 0)
	}

	// A 304 renews a copy's caching rules and merges non-null validators while
	// keeping its data.
	@(test)
	storage__tests__offline_database__a_renewal_keeps_the_data_and_takes_the_caching_rules :: proc(t: ^testing.T) {
		testkit.begin(t)
		db := offline_database_make(":memory:")
		defer offline_database_destroy(&db)

		for resource in ([]Resource{style("https://example.com/style"), tile("https://example.com/{z}/{x}/{y}.pbf", 0, 0, 0)}) {
			response := with_data(bytes_("first"))
			response.etag = "v1"
			response.modified = at(50)
			response.caching = Caching {
				expires         = at(100),
				must_revalidate = true,
			}
			put(&db, resource, response)
			testing.expect(t, get_stored(t, &db, resource).caching == response.caching)

			// A 304 without etag/modified preserves the existing validators.
			not_modified := response_not_modified(context.temp_allocator)
			not_modified.caching.expires = at(1000)
			expect_put(t, &db, resource, not_modified, false, 0)
			stored := get_stored(t, &db, resource)
			testing.expect(t, stored.caching == not_modified.caching)
			expect_data(t, response_data(&stored), "first")
			testing.expect_value(t, stored.etag, "v1")
			testing.expect_value(t, stored.modified, at(50))

			// A 304 with updated validators (RFC 9111 §4.3.4) updates them without
			// touching the stored payload.
			updated := response_not_modified(context.temp_allocator)
			updated.caching.expires = at(2000)
			updated.etag = "v2"
			updated.modified = at(150)
			expect_put(t, &db, resource, updated, false, 0)
			stored = get_stored(t, &db, resource)
			testing.expect(t, stored.caching == updated.caching)
			expect_data(t, response_data(&stored), "first")
			testing.expect_value(t, stored.etag, "v2")
			testing.expect_value(t, stored.modified, at(150))
		}
	}

	@(test)
	storage__tests__offline_database__a_region_keeps_its_definition_and_metadata :: proc(t: ^testing.T) {
		testkit.begin(t)
		geometry, geometry_err := offline_geometry_region_definition_make(
			"https://example.com/style",
			geo_types.point_make(f64(-122.5744), f64(37.6609)),
			0.0,
			2.0,
			1.0,
			false,
			context.temp_allocator,
		)
		testing.expect(t, geometry_err == nil)
		definitions := [?]Offline_Region_Definition {
			pyramid(5.0, 6.0, true),
			pyramid(5.0, 6.0, false),
			pyramid(0.0, math.INF_F64, false),
			geometry,
		}
		for &definition in definitions {
			db := offline_database_make(":memory:")
			defer offline_database_destroy(&db)
			region, err := offline_database_create_region(&db, &definition, {1, 2, 3})
			defer offline_region_destroy(&region)
			expect_ok(t, err)
			testing.expect(t, offline_region_definition_equal(&region.definition, &definition))
			testing.expect(t, slice.equal(region.metadata[:], []u8{1, 2, 3}))
			expect_regions(t, &db, {&region})
			{
				same, ok, region_err := offline_database_region(&db, region.id)
				defer offline_region_destroy(&same)
				expect_ok(t, region_err)
				testing.expect(t, ok && offline_region_equal(&same, &region))
			}
			{
				stored, stored_err := offline_database_region_definition(&db, region.id)
				defer offline_region_definition_destroy(&stored)
				expect_ok(t, stored_err)
				testing.expect(t, offline_region_definition_equal(&stored, &definition))
			}
			{
				none, ok, region_err := offline_database_region(&db, region.id + 1)
				defer offline_region_destroy(&none)
				expect_ok(t, region_err)
				testing.expect(t, !ok)
			}

			{
				updated, update_err := offline_database_update_metadata(&db, region.id, {4, 5, 6})
				defer delete(updated)
				expect_ok(t, update_err)
			}
			{
				updated, ok, region_err := offline_database_region(&db, region.id)
				defer offline_region_destroy(&updated)
				expect_ok(t, region_err)
				testing.expect(t, ok && slice.equal(updated.metadata[:], []u8{4, 5, 6}))
			}
			metadata, missing := offline_database_update_metadata(&db, region.id + 1, {7})
			defer delete(metadata)
			id, not_found := missing.(Database_Error_Region_Not_Found)
			testing.expectf(t, not_found && i64(id) == region.id + 1, "%s", error_text(missing))
		}
	}

	@(test)
	storage__tests__offline_database__a_regions_status_counts_its_resources_and_tiles :: proc(t: ^testing.T) {
		testkit.begin(t)
		db := offline_database_make(":memory:")
		defer offline_database_destroy(&db)
		region := region(t, &db, pyramid(5.0, 6.0, false))
		defer offline_region_destroy(&region)
		testing.expect_value(t, completed_status(t, &db, region.id), Offline_Region_Status{})

		style_size := put_region_resource(&db, region.id, style("http://example.com/"), with_data(bytes_("data")))
		status := completed_status(t, &db, region.id)
		testing.expect_value(t, status.completed_resource_count, 1)
		testing.expect_value(t, status.completed_resource_size, style_size)
		testing.expect_value(t, status.completed_tile_count, 0)
		testing.expect_value(t, status.completed_tile_size, 0)

		tile_size := put_region_resource(
			&db,
			region.id,
			tile("http://example.com/", 0, 0, 0),
			with_data(bytes_("data")),
		)
		status = completed_status(t, &db, region.id)
		testing.expect_value(t, status.completed_resource_count, 2)
		testing.expect_value(t, status.completed_resource_size, style_size + tile_size)
		testing.expect_value(t, status.completed_tile_count, 1)
		testing.expect_value(t, status.completed_tile_size, tile_size)
	}

	@(test)
	storage__tests__offline_database__the_ambient_cache_evicts_the_least_recently_used :: proc(t: ^testing.T) {
		testkit.begin(t)
		db := offline_database_make(":memory:")
		defer offline_database_destroy(&db)
		expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, 1024 * 100))

		// One over what fits.
		for i in 1 ..= 101 {
			resource := style(fmt.tprintf("http://example.com/%d", i))
			put(&db, resource, with_data(incompressible(1024, context.temp_allocator)))
			testing.expectf(t, has(&db, resource), "%d", i)
		}
		testing.expect(t, !has(&db, style("http://example.com/1")))
	}
}

when HAS_CACHE_DATABASE {
	// An instruction: its opcode, `p1` and `p2`.
	Explain_Ops_Result :: struct {
		opcode: string, // In temp memory.
		p1:     i64,
		p2:     i64,
	}

	// SQLite VDBE instructions (`opcode`, `p1`, `p2`) from `EXPLAIN <sql>`. In
	// temp memory.
	explain_ops :: proc(t: ^testing.T, path, sql: string, loc := #caller_location) -> []Explain_Ops_Result {
		ops := make([dynamic]Explain_Ops_Result, context.temp_allocator)
		connection, err := rusqlite.connection_open_with_flags(path, {.Read_Only})
		defer rusqlite.connection_destroy(&connection)
		if !expect_sqlite_ok(t, err, loc) {
			return ops[:]
		}
		statement, prepare_err := rusqlite.connection_prepare(&connection, fmt.tprintf("EXPLAIN %s", sql))
		defer rusqlite.statement_destroy(&statement)
		if !expect_sqlite_ok(t, prepare_err, loc) {
			return ops[:]
		}
		rows, query_err := rusqlite.statement_query(&statement)
		defer rusqlite.rows_destroy(&rows)
		if !expect_sqlite_ok(t, query_err, loc) {
			return ops[:]
		}
		read :: proc(row: ^rusqlite.Row) -> (op: Explain_Ops_Result, err: rusqlite.Error) {
			op.opcode = rusqlite.row_get(row, string, 1, context.temp_allocator) or_return
			op.p1 = rusqlite.row_get(row, i64, 2) or_return
			op.p2 = rusqlite.row_get(row, i64, 3) or_return
			return
		}
		for {
			row, next_err := rusqlite.rows_next(&rows)
			if !expect_sqlite_ok(t, next_err, loc) || row == nil {
				break
			}
			op, read_err := read(row)
			expect_sqlite_ok(t, read_err, loc)
			append(&ops, op)
		}
		return ops[:]
	}

	rootpage :: proc(t: ^testing.T, path, name: string, loc := #caller_location) -> i64 {
		return query(t, i64, path, fmt.tprintf("SELECT rootpage FROM sqlite_master WHERE name = '%s'", name), loc)
	}

	@(test)
	storage__tests__offline_database__the_ambient_caches_size_is_read_from_indexes_not_from_every_copy :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		path := temp_path("offline.db")
		defer temp_path_destroy(&path)
		expected_bytes := i64(0)
		{
			db := offline_database_make(path.path)
			defer offline_database_destroy(&db)
			region := region(t, &db, world())
			defer offline_region_destroy(&region)
			for i in 0 ..< 20 {
				response := with_data(incompressible(1024 + i, context.temp_allocator))
				resource_url := fmt.tprintf("https://example.com/style/%d", i)
				tile_url := "https://example.com/{z}/{x}/{y}"
				put(&db, style(resource_url), response)
				put(&db, tile(tile_url, u32(i), 0, 10), response)
				expected_bytes += i64(1024 + i) + i64(len(resource_url)) + 32
				expected_bytes += i64(1024 + i) + i64(len(tile_url)) + 32
			}
			expiring := with_data(bytes_("expiring"))
			expiring.caching.expires = now()
			expiring.etag = "etag"
			put(&db, tile("https://example.com/{z}/{x}/{y}", 0, 1, 10), expiring)
			expected_bytes += i64(len("expiring")) + i64(len("https://example.com/{z}/{x}/{y}")) + 32
			put(&db, style("https://example.com/no-content"), no_content())
			expected_bytes += i64(len("https://example.com/no-content")) + 32
			put_region_resource(
				&db,
				region.id,
				style("https://example.com/region"),
				with_data(incompressible(4096, context.temp_allocator)),
			)
			put_region_resource(&db, region.id, tile("https://example.com/{z}/{x}/{y}", 0, 2, 10), expiring)
		}

		testing.expect_value(t, query(t, i64, path.path, AMBIENT_CACHE_SIZE_SQL), expected_bytes)

		// SQLite 3.41+ (macOS 14+, iOS 17+, bundled) reads the precomputed size
		// from the expression index cursors and never executes a `Column` read on
		// the underlying `tiles` or `resources` table cursors (even when SQLite
		// emits a `DeferredSeek` cursor, and across both 3.41-3.47 `USING INDEX`
		// and 3.48+ `USING COVERING INDEX` plan text).
		if rusqlite.version_number() >= 3_041_000 {
			ops := explain_ops(t, path.path, AMBIENT_CACHE_SIZE_SQL)
			// Whether a cursor that `opcode` opens on the table or index `name` is
			// one of those that `Column` reads.
			reads_columns :: proc(
				t: ^testing.T,
				path: string,
				ops: []Explain_Ops_Result,
				opcode, name: string,
			) -> bool {
				page := rootpage(t, path, name)
				for op in ops {
					if op.opcode != opcode || op.p2 != page {
						continue
					}
					for column in ops {
						if column.opcode == "Column" && column.p1 == op.p1 {
							return true
						}
					}
				}
				return false
			}

			for table in ([]string{"tiles", "resources"}) {
				testing.expectf(
					t,
					!reads_columns(t, path.path, ops, "OpenRead", table),
					"%s table columns were read directly: %v",
					table,
					ops,
				)
			}
			for index in ([]string{"tiles_size_1", "resources_size_1"}) {
				testing.expectf(
					t,
					reads_columns(t, path.path, ops, "OpenRead", index),
					"%s was not read as a covering index: %v",
					index,
					ops,
				)
			}
		}

		// Cache-hit touches, 304 renewals, and invalidations must not write to the
		// size indexes.
		tiles_size_page := rootpage(t, path.path, "tiles_size_1")
		for sql in ([]string{"UPDATE tiles SET accessed = MAX(accessed, 1) WHERE id = 1", "UPDATE tiles SET accessed = 1, expires = 2, must_revalidate = 0, " + "etag = COALESCE('v2', etag), modified = COALESCE(3, modified) " + "WHERE url_template = 'u' AND pixel_ratio = 1 AND x = 0 AND y = 0 AND z = 0", "UPDATE tiles SET expires = MIN(IFNULL(expires, 1), 1) WHERE id NOT IN (SELECT tile_id FROM region_tiles)"}) {
			for op in explain_ops(t, path.path, sql) {
				testing.expectf(
					t,
					op.opcode != "OpenWrite" || op.p2 != tiles_size_page,
					"wrote tiles_size_1 for: %s",
					sql,
				)
			}
		}
	}

	@(test)
	storage__tests__offline_database__stale_size_indexes_are_replaced_and_high_limit_skips_scanning :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		path := temp_path("offline.db")
		defer temp_path_destroy(&path)
		{
			db := offline_database_make(path.path)
			defer offline_database_destroy(&db)
			put(&db, style("https://example.com/a"), with_data(incompressible(4096, context.temp_allocator)))
		}
		// Simulate an earlier release's v6 database with an obsolete size index
		// and no current size indexes.
		sql(
			t,
			path.path,
			"DROP INDEX tiles_size_1; " +
			"DROP INDEX resources_size_1; " +
			"CREATE INDEX tiles_size_0 ON tiles (IFNULL(LENGTH(data), 0));",
		)

		// Raising the limit above the database's total used pages skips the
		// ambient-size query and index creation entirely.
		{
			db := offline_database_make(path.path)
			defer offline_database_destroy(&db)
			expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, 100 * 1024 * 1024))
		}
		testing.expect_value(t, size_indexes(t, path.path), "tiles_size_0")

		// A write or shrinking limit computes the ambient size, dropping the stale
		// index and creating the current ones.
		{
			db := offline_database_make(path.path)
			defer offline_database_destroy(&db)
			put(&db, style("https://example.com/b"), with_data(incompressible(4096, context.temp_allocator)))
		}
		assert_current_schema(t, path.path, "upgraded size indexes")
	}

	@(test)
	storage__tests__offline_database__a_renewal_succeeds_without_evicting_when_the_cache_is_full :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		db := offline_database_make(":memory:")
		defer offline_database_destroy(&db)
		resource := style("https://example.com/style")
		initial := with_data(incompressible(64 * 1024, context.temp_allocator))
		initial.caching.expires = at(100)
		put(&db, resource, initial)
		// Tight limit: the stored copy fills the cache, leaving less than a page.
		expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, 64 * 1024 + 512))

		renewal := response_not_modified(context.temp_allocator)
		renewal.caching.expires = at(2000)
		put(&db, resource, renewal)

		stored, ok := get(&db, resource)
		testing.expect(t, ok, "the renewed copy stays stored")
		testing.expect_value(t, stored.caching.expires, at(2000))
	}

	// Each resource with the same response, in temp memory. The copies share
	// the response's body, as nothing frees them.
	answers :: proc(resources: []Resource, response: Response) -> []Offline_Download_Buffer {
		batch := make([]Offline_Download_Buffer, len(resources), context.temp_allocator)
		for resource, i in resources {
			batch[i] = {resource, response}
		}
		return batch
	}

	@(test)
	storage__tests__offline_database__deleting_a_large_region_evicts_all_orphaned_copies_and_clear_resets_tracked_size :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		db := offline_database_make(":memory:")
		defer offline_database_destroy(&db)
		expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, 0))
		region := region(t, &db, world())
		defer offline_region_destroy(&region)
		batch := make([dynamic]Offline_Download_Buffer, context.temp_allocator)
		for i in 0 ..< 70 {
			append(
				&batch,
				Offline_Download_Buffer {
					style(fmt.tprintf("https://example.com/region/%d", i)),
					with_data(incompressible(2048, context.temp_allocator)),
				},
			)
		}
		status: Offline_Region_Status
		offline_database_put_region_resources(&db, region.id, batch[:], &status)

		expect_ok(t, offline_database_delete_region(&db, &region))
		for i in ([]int{0, 49, 50, 69}) {
			testing.expectf(t, !has(&db, style(fmt.tprintf("https://example.com/region/%d", i))), "entry %d", i)
		}

		// After clearing the ambient cache, tracked size resets to 0 so new entries
		// fit without evicting against a stale pre-clear size.
		expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, 40 * 1024))
		for i in 0 ..< 8 {
			put(
				&db,
				style(fmt.tprintf("https://example.com/pre/%d", i)),
				with_data(incompressible(4096, context.temp_allocator)),
			)
		}
		expect_ok(t, offline_database_clear_ambient_cache(&db))
		for i in 0 ..< 4 {
			put(
				&db,
				style(fmt.tprintf("https://example.com/post/%d", i)),
				with_data(incompressible(4096, context.temp_allocator)),
			)
		}
		for i in 0 ..< 4 {
			testing.expectf(t, has(&db, style(fmt.tprintf("https://example.com/post/%d", i))), "post %d", i)
		}
	}

	@(test)
	storage__tests__offline_database__region_resources_neither_count_toward_nor_leave_the_ambient_cache :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		db := offline_database_make(":memory:")
		defer offline_database_destroy(&db)
		// Two resources of 100 KB, and their pages.
		expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, 2 * (100 * 1024 + 4096)))
		response := with_data(incompressible(100 * 1024, context.temp_allocator))
		region := region(t, &db, world())
		defer offline_region_destroy(&region)

		put(&db, style("http://example.com/ambient1.json"), response)
		batched := make([dynamic]Resource, context.temp_allocator)
		for i in 0 ..< 5 {
			put_region_resource(&db, region.id, style(fmt.tprintf("http://example.com/single/%d", i)), response)
			append(&batched, style(fmt.tprintf("http://example.com/batch/%d", i)))
		}
		status: Offline_Region_Status
		offline_database_put_region_resources(&db, region.id, answers(batched[:], response), &status)
		put(&db, style("http://example.com/ambient2.json"), response)

		for url in ([]string{"ambient1.json", "ambient2.json", "single/0", "single/4", "batch/0", "batch/4"}) {
			testing.expectf(t, has(&db, style(fmt.tprintf("http://example.com/%s", url))), "%s", url)
		}
	}

	// How a region comes to hold a copy that the ambient cache had.
	Claim :: enum {
		Marks,
		Stores,
		Renews,
		Merges,
	}

	@(test)
	storage__tests__offline_database__copies_that_a_region_takes_from_the_ambient_cache_make_room_in_it__case_1_marked_as_used__tiles_1_false :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		copies_that_a_region_takes_from_the_ambient_cache_make_room_in_it(t, .Marks, false)
	}

	@(test)
	storage__tests__offline_database__copies_that_a_region_takes_from_the_ambient_cache_make_room_in_it__case_1_marked_as_used__tiles_2_true :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		copies_that_a_region_takes_from_the_ambient_cache_make_room_in_it(t, .Marks, true)
	}

	@(test)
	storage__tests__offline_database__copies_that_a_region_takes_from_the_ambient_cache_make_room_in_it__case_2_downloaded_again__tiles_1_false :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		copies_that_a_region_takes_from_the_ambient_cache_make_room_in_it(t, .Stores, false)
	}

	@(test)
	storage__tests__offline_database__copies_that_a_region_takes_from_the_ambient_cache_make_room_in_it__case_2_downloaded_again__tiles_2_true :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		copies_that_a_region_takes_from_the_ambient_cache_make_room_in_it(t, .Stores, true)
	}

	@(test)
	storage__tests__offline_database__copies_that_a_region_takes_from_the_ambient_cache_make_room_in_it__case_3_renewed__tiles_1_false :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		copies_that_a_region_takes_from_the_ambient_cache_make_room_in_it(t, .Renews, false)
	}

	@(test)
	storage__tests__offline_database__copies_that_a_region_takes_from_the_ambient_cache_make_room_in_it__case_3_renewed__tiles_2_true :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		copies_that_a_region_takes_from_the_ambient_cache_make_room_in_it(t, .Renews, true)
	}

	@(test)
	storage__tests__offline_database__copies_that_a_region_takes_from_the_ambient_cache_make_room_in_it__case_4_merged_from_another_database__tiles_1_false :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		copies_that_a_region_takes_from_the_ambient_cache_make_room_in_it(t, .Merges, false)
	}

	@(test)
	storage__tests__offline_database__copies_that_a_region_takes_from_the_ambient_cache_make_room_in_it__case_4_merged_from_another_database__tiles_2_true :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		copies_that_a_region_takes_from_the_ambient_cache_make_room_in_it(t, .Merges, true)
	}

	copies_that_a_region_takes_from_the_ambient_cache_make_room_in_it :: proc(
		t: ^testing.T,
		claim: Claim,
		tiles: bool,
	) {
		// Two copies of a kind under `name`: tiles, or resources that are none.
		two :: proc(name: string, tiles: bool) -> [2]Resource {
			resources: [2]Resource
			for x in 0 ..< 2 {
				if tiles {
					url := strings.concatenate({"http://example.com/", name, "/{z}/{x}/{y}"}, context.temp_allocator)
					resources[x] = tile(url, u32(x), 0, 1)
				} else {
					resources[x] = style(fmt.tprintf("http://example.com/%s/%d", name, x))
				}
			}
			return resources
		}
		main := temp_path("main.db")
		defer temp_path_destroy(&main)
		db := offline_database_make(main.path)
		defer offline_database_destroy(&db)
		// Two resources of 100 KB, and their pages.
		expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, 2 * (100 * 1024 + 4096)))
		response := with_data(incompressible(100 * 1024, context.temp_allocator))
		browsed := two("browsed", tiles)
		for resource in browsed {
			put(&db, resource, response)
		}

		status: Offline_Region_Status
		switch claim {
		case .Marks:
			region := region(t, &db, world())
			defer offline_region_destroy(&region)
			offline_database_mark_used_resources(&db, region.id, browsed[:])
		case .Stores:
			region := region(t, &db, world())
			defer offline_region_destroy(&region)
			offline_database_put_region_resources(&db, region.id, answers(browsed[:], response), &status)
		case .Renews:
			region := region(t, &db, world())
			defer offline_region_destroy(&region)
			not_modified := response_not_modified(context.temp_allocator)
			offline_database_put_region_resources(&db, region.id, answers(browsed[:], not_modified), &status)
		case .Merges:
			side_path := temp_path_sibling(&main, "side.db")
			{
				side := offline_database_make(side_path)
				defer offline_database_destroy(&side)
				region := region(t, &side, world())
				defer offline_region_destroy(&region)
				offline_database_put_region_resources(&side, region.id, answers(browsed[:], response), &status)
			}
			merged, err := offline_database_merge_database(&db, side_path)
			defer offline_regions_destroy(&merged)
			expect_ok(t, err)
		}

		ambient := two("ambient", tiles)
		for resource in ambient {
			put(&db, resource, response)
		}
		for resources in ([][]Resource{browsed[:], ambient[:]}) {
			for resource in resources {
				testing.expectf(t, has(&db, resource), "%s", resource.url)
			}
		}
	}

	@(test)
	storage__tests__offline_database__a_response_larger_than_the_ambient_cache_is_not_stored :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			maximum: u64,
			size:    int,
		}
		for c in ([]Case{{100 * 1024, 100 * 1024 + 4096}, {0, 1024}}) {
			db := offline_database_make(":memory:")
			defer offline_database_destroy(&db)
			expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, c.maximum))
			// A region keeps the database in use with an ambient cache of 0.
			region := region(t, &db, world())
			defer offline_region_destroy(&region)

			resource := style("http://example.com/big")
			inserted, _ := put(&db, resource, with_data(incompressible(c.size, context.temp_allocator)))
			testing.expectf(t, !inserted, "%d bytes in %d", c.size, c.maximum)
			testing.expectf(t, !has(&db, resource), "%d bytes in %d", c.size, c.maximum)
		}
	}
}

when HAS_CACHE_DATABASE {
	@(test)
	storage__tests__offline_database__an_offline_region_distinguishes_absent_tiles_from_empty_ones_after_a_merge :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		main := temp_path("main.db")
		defer temp_path_destroy(&main)
		side := temp_path_sibling(&main, "side.db")
		tile_at :: proc(x: u32) -> Resource {
			return tile("https://example.com/{z}/{x}/{y}", x, 0, 2)
		}
		tiles := [?]Offline_Download_Buffer {
			{tile_at(0), response_absent_tile(context.temp_allocator)},
			{tile_at(1), no_content()},
			{tile_at(2), with_data(bytes_(""))},
		}
		{
			db := offline_database_make(side)
			defer offline_database_destroy(&db)
			region := region(t, &db, world())
			defer offline_region_destroy(&region)
			status: Offline_Region_Status
			offline_database_put_region_resources(&db, region.id, tiles[:], &status)
		}

		db := offline_database_make(main.path)
		defer offline_database_destroy(&db)
		merged, err := offline_database_merge_database(&db, side)
		defer offline_regions_destroy(&merged)
		expect_ok(t, err)
		if !testing.expect(t, len(merged) > 0) {
			return
		}
		status := completed_status(t, &db, merged[0].id)
		testing.expect_value(t, status.completed_tile_count, 3)
		testing.expect_value(t, status.completed_tile_size, 0)
		for &expected in tiles {
			stored := get_stored(t, &db, expected.resource)
			testing.expect(t, response_body_equal(&stored.body, &expected.response.body))
			size, _, ok := offline_database_check_region_resource(&db, &expected.resource)
			testing.expect(t, ok && size == 0)
		}
	}

	// A region's copy reports its stored size and freshness, and a 304 for it
	// reports the stored size again.
	@(test)
	storage__tests__offline_database__a_region_resource_reports_its_size_and_freshness :: proc(t: ^testing.T) {
		testkit.begin(t)
		db := offline_database_make(":memory:")
		defer offline_database_destroy(&db)
		region := region(t, &db, world())
		defer offline_region_destroy(&region)

		for resource in ([]Resource{style("http://example.com/style.json"), tile("http://example.com/{z}/{x}/{y}", 0, 0, 0)}) {
			fresh :: proc(db: ^Offline_Database, resource: Resource) -> (size: u64, fresh: bool, ok: bool) {
				resource := resource
				caching: Caching
				size, caching, ok = offline_database_check_region_resource(db, &resource)
				return size, ok && is_fresh(caching), ok
			}
			_, _, ok := fresh(&db, resource)
			testing.expect(t, !ok)
			size := put_region_resource(&db, region.id, resource, with_data(bytes_("first")))
			testing.expect_value(t, size, 5)
			stored_size, fresh_now, held := fresh(&db, resource)
			testing.expect(t, held && stored_size == 5 && fresh_now)

			expect_ok(t, offline_database_invalidate_region(&db, region.id))
			stored_size, fresh_now, held = fresh(&db, resource)
			testing.expect(t, held && stored_size == 5 && !fresh_now)

			not_modified := response_not_modified(context.temp_allocator)
			not_modified.caching.expires = at(i64(now()) + 3600)
			size = put_region_resource(&db, region.id, resource, not_modified)
			testing.expect_value(t, size, 5)
			stored_size, fresh_now, held = fresh(&db, resource)
			testing.expect(t, held && stored_size == 5 && fresh_now)
		}
	}

	@(test)
	storage__tests__offline_database__invalidating_a_region_or_the_ambient_cache_leaves_the_others_fresh :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		db := offline_database_make(":memory:")
		defer offline_database_destroy(&db)
		response := no_content()
		response.caching.expires = at(i64(now()) + 3600)

		ambient := [?]Resource{tile("https://example.com/ambient", 0, 0, 0), style("https://example.com/ambient")}
		for resource in ambient {
			put(&db, resource, response)
		}
		In_Region :: struct {
			region:    Offline_Region, // Owned.
			resources: [2]Resource,
		}
		regions: [2]In_Region
		defer for &in_region in regions {
			offline_region_destroy(&in_region.region)
		}
		for name, i in ([]string{"region1", "region2"}) {
			url := fmt.tprintf("https://example.com/%s", name)
			regions[i] = {region(t, &db, pyramid(5.0, 6.0, true)), {tile(url, 0, 0, 0), style(url)}}
			for resource in regions[i].resources {
				put_region_resource(&db, regions[i].region.id, resource, response)
			}
		}
		region1, region2 := &regions[0], &regions[1]

		expect_ok(t, offline_database_invalidate_region(&db, region1.region.id))
		// How many of the resources are fresh.
		count_fresh :: proc(t: ^testing.T, db: ^Offline_Database, resources: []Resource) -> int {
			count := 0
			for resource in resources {
				count += int(is_fresh(get_stored(t, db, resource).caching))
			}
			return count
		}
		testing.expect_value(t, count_fresh(t, &db, ambient[:]), 2)
		testing.expect_value(t, count_fresh(t, &db, region1.resources[:]), 0)
		testing.expect_value(t, count_fresh(t, &db, region2.resources[:]), 2)

		expect_ok(t, offline_database_invalidate_ambient_cache(&db))
		// Stale, but still usable.
		for resources in ([][]Resource{ambient[:], region1.resources[:]}) {
			for resource in resources {
				caching := get_stored(t, &db, resource).caching
				testing.expectf(t, !is_fresh(caching) && is_usable(caching), "%v %s", resource.kind, resource.url)
			}
		}
		testing.expect_value(t, count_fresh(t, &db, region2.resources[:]), 2)

		// Invalidating again, or a region that doesn't exist, succeeds, and
		// deletes nothing.
		expect_ok(t, offline_database_invalidate_region(&db, region2.region.id))
		expect_ok(t, offline_database_invalidate_region(&db, region2.region.id))
		expect_ok(t, offline_database_invalidate_region(&db, 123))
		expect_region_count(t, &db, 2)
	}

	@(test)
	storage__tests__offline_database__invalidated_copies_stay_usable_unless_they_must_revalidate :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		db := offline_database_make(":memory:")
		defer offline_database_destroy(&db)
		region := region(t, &db, world())
		defer offline_region_destroy(&region)
		in_secs :: proc(secs: i64) -> Maybe(Timestamp) {
			return at(i64(now()) + secs)
		}
		cases := [?]Caching {
			{expires = in_secs(3600), must_revalidate = true},
			{expires = in_secs(3600), must_revalidate = false},
			{},
			{expires = in_secs(-60), must_revalidate = true},
		}
		tile_at :: proc(y: int) -> Resource {
			return tile("https://example.com/{z}/{x}/{y}.pbf", 0, u32(y), 1)
		}
		for caching, y in cases {
			response := with_data(bytes_("data"))
			response.caching = caching
			put_region_resource(&db, region.id, tile_at(y), response)
		}

		expect_ok(t, offline_database_invalidate_region(&db, region.id))

		for before, y in cases {
			caching := get_stored(t, &db, tile_at(y)).caching
			testing.expectf(t, !is_fresh(caching), "%v", before)
			testing.expectf(t, is_usable(caching) == !before.must_revalidate, "%v", before)
		}
	}

	// A region's expiry reports when its resources go stale and stop being
	// usable, and how many are stale or unusable now.
	@(test)
	storage__tests__offline_database__a_regions_expiry_reports_its_stale_and_unusable_resources :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		db := offline_database_make(":memory:")
		defer offline_database_destroy(&db)
		region := region(t, &db, world())
		defer offline_region_destroy(&region)
		expiry, err := offline_database_region_expiry(&db, region.id)
		expect_ok(t, err)
		testing.expect(t, expiry == Offline_Region_Expiry{})

		now_ := i64(now())
		Case :: struct {
			resource: Resource,
			caching:  Caching,
		}
		for c in ([]Case {
				// Fresh for an hour, then usable stale.
				{tile("https://example.com/{z}/{x}/{y}.pbf", 0, 0, 1), {expires = at(now_ + 3600), must_revalidate = false}},
				// Stale, and usable.
				{tile("https://example.com/{z}/{x}/{y}.pbf", 0, 1, 1), {expires = at(now_ - 60), must_revalidate = false}},
				// Stale, and unusable without the server.
				{style("https://example.com/style.json"), {expires = at(now_ - 30), must_revalidate = true}},
				// Never stale.
				{style("https://example.com/sprite.json"), {}},
			}) {
			response := with_data(bytes_("data"))
			response.caching = c.caching
			put_region_resource(&db, region.id, c.resource, response)
		}

		expiry, err = offline_database_region_expiry(&db, region.id)
		expect_ok(t, err)
		testing.expect_value(t, expiry.stale_after, at(now_ - 60))
		testing.expect_value(t, expiry.usable_offline_until, at(now_ - 30))
		testing.expect_value(t, expiry.stale_resource_count, 2)
		testing.expect_value(t, expiry.unusable_resource_count, 1)
	}

	// 20 resources of 64 KB that don't compress, at URLs that start with
	// `prefix`. In temp memory.
	resources :: proc(prefix: string) -> []Offline_Download_Buffer {
		response := with_data(incompressible(64 * 1024, context.temp_allocator))
		made := make([dynamic]Resource, context.temp_allocator)
		for i in 0 ..< 10 {
			append(
				&made,
				tile(fmt.tprintf("https://example.com/%s/tile_%d", prefix, i), 0, 0, 0),
				style(fmt.tprintf("https://example.com/%s/style_%d", prefix, i)),
			)
		}
		return answers(made[:], response)
	}

	@(test)
	storage__tests__offline_database__deleting_a_region_frees_its_pages_at_once_or_once_packed :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := temp_path("offline.db")
		defer temp_path_destroy(&path)
		{
			db := offline_database_make(path.path)
			offline_database_destroy(&db)
		}
		initial_size := file_size(t, path.path)
		{
			db := offline_database_make(path.path)
			defer offline_database_destroy(&db)
			// A deleted region's resources move to the ambient cache, which
			// holds nothing.
			expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, 0))
			region1 := region(t, &db, pyramid(5.0, 6.0, true))
			defer offline_region_destroy(&region1)
			region2 := region(t, &db, pyramid(5.0, 6.0, true))
			defer offline_region_destroy(&region2)
			status1, status2: Offline_Region_Status
			offline_database_put_region_resources(&db, region1.id, resources("region1"), &status1)
			offline_database_put_region_resources(&db, region2.id, resources("region2"), &status2)
			size_with_two_regions := file_size(t, path.path)

			offline_database_run_pack_database_automatically(&db, false)
			expect_ok(t, offline_database_delete_region(&db, &region1))
			expect_regions(t, &db, {&region2})
			testing.expectf(t, file_size(t, path.path) == size_with_two_regions, "unpacked")
			expect_ok(t, offline_database_pack(&db))
			size_with_one_region := file_size(t, path.path)
			testing.expect(t, size_with_one_region < size_with_two_regions)

			offline_database_run_pack_database_automatically(&db, true)
			expect_ok(t, offline_database_delete_region(&db, &region2))
			testing.expect(t, file_size(t, path.path) < size_with_one_region)
		}
		testing.expect_value(t, file_size(t, path.path), initial_size)
	}

	@(test)
	storage__tests__offline_database__clearing_the_ambient_cache_frees_its_pages_at_once_or_once_packed :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		for autopack in ([]bool{true, false}) {
			path := temp_path("offline.db")
			defer temp_path_destroy(&path)
			db := offline_database_make(path.path)
			defer offline_database_destroy(&db)
			initial_size := file_size(t, path.path)
			offline_database_run_pack_database_automatically(&db, autopack)
			for answered in resources("ambient") {
				put(&db, answered.resource, answered.response)
			}
			populated_size := file_size(t, path.path)
			testing.expect(t, populated_size > initial_size)

			expect_ok(t, offline_database_clear_ambient_cache(&db))
			testing.expectf(
				t,
				file_size(t, path.path) == (initial_size if autopack else populated_size),
				"autopack: %v",
				autopack,
			)
			expect_ok(t, offline_database_pack(&db))
			testing.expectf(t, file_size(t, path.path) == initial_size, "autopack: %v", autopack)
		}
	}

	// What a thread of `two_connections_share_a_database_file` does and found.
	Sharing_Thread :: struct {
		db:          Offline_Database, // Owned.
		clear:       bool, // it clears the ambient cache halfway
		wrong_sizes: int,
		missing:     int,
		clear_fails: int,
	}

	@(test)
	storage__tests__offline_database__two_connections_share_a_database_file :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := temp_path("offline.db")
		defer temp_path_destroy(&path)
		sharing := [2]Sharing_Thread {
			{db = offline_database_make(path.path)},
			{db = offline_database_make(path.path), clear = true},
		}
		defer for &s in sharing {
			offline_database_destroy(&s.db)
		}

		threads: [2]^thread.Thread
		for &s, i in sharing {
			threads[i] = thread.create_and_start_with_poly_data(
			&s,
			proc(s: ^Sharing_Thread) {
				// Not the test's whole context, whose temp memory is the test's
				// thread's: this thread has its own.
				context.allocator = s.db.allocator
				defer support.run_thread_destructors()
				for i in 0 ..< 100 {
					defer free_all(context.temp_allocator)
					resource := style("https://example.com/test")
					_, size := put(&s.db, resource, with_data(bytes_("first")))
					s.wrong_sizes += int(size != 5)
					s.missing += int(!has(&s.db, resource))
					if s.clear && i == 50 {
						s.clear_fails += int(offline_database_clear_ambient_cache(&s.db) != nil)
					}
				}
			},
			)
		}
		for running in threads {
			thread.join(running)
			thread.destroy(running)
		}
		for s, i in sharing {
			testing.expectf(t, s.wrong_sizes == 0, "connection %d: %d wrong sizes", i + 1, s.wrong_sizes)
			testing.expectf(t, s.missing == 0, "connection %d: %d copies missing", i + 1, s.missing)
			testing.expectf(t, s.clear_fails == 0, "connection %d: clearing failed", i + 1)
		}
	}
}

when HAS_CACHE_DATABASE {
	// A region that `side_database` makes: its name and definition.
	Side_Database_Region :: struct {
		name:       string,
		definition: Offline_Region_Definition,
	}

	// A side database, in the directory of `main`, with region `definition`
	// holding a shared tile and a style named for `name`, and an ambient tile
	// and style. Its path is in temp memory.
	side_database :: proc(
		t: ^testing.T,
		main: ^Temp_Path,
		regions: []Side_Database_Region,
		loc := #caller_location,
	) -> string {
		path := temp_path_sibling(main, "side.db")
		side := offline_database_make(path)
		defer offline_database_destroy(&side)
		put(&side, tile("https://example.com/ambient", 0, 0, 0), with_data(bytes_("ambient")))
		put(&side, style("https://example.com/ambient"), with_data(bytes_("ambient")))
		for &r in regions {
			name := r.name
			region, err := offline_database_create_region(&side, &r.definition, transmute([]u8)name)
			defer offline_region_destroy(&region)
			expect_ok(t, err, loc)
			put_region_resource(
				&side,
				region.id,
				tile("https://example.com/shared", 0, 0, 0),
				with_data(bytes_("shared")),
			)
			put_region_resource(
				&side,
				region.id,
				style(fmt.tprintf("https://example.com/%s", name)),
				with_data(bytes_(name)),
			)
		}
		return path
	}

	@(test)
	storage__tests__offline_database__merging_adds_the_regions_of_another_database_with_their_resources :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		main := temp_path("offline.db")
		defer temp_path_destroy(&main)
		db := offline_database_make(main.path)
		defer offline_database_destroy(&db)
		existing := region(t, &db, pyramid(1.0, 2.0, false))
		defer offline_region_destroy(&existing)
		side := side_database(t, &main, {{"one", pyramid(5.0, 6.0, true)}, {"two", pyramid(7.0, 8.0, true)}})
		// A side database without the size indexes still merges cleanly.
		sql(t, side, "DROP INDEX tiles_size_1; DROP INDEX resources_size_1;")

		merged, err := offline_database_merge_database(&db, side)
		defer offline_regions_destroy(&merged)
		expect_ok(t, err)
		if testing.expect_value(t, len(merged), 2) {
			testing.expect_value(t, string(merged[0].metadata[:]), "one")
			testing.expect_value(t, string(merged[1].metadata[:]), "two")
		}
		regions, list_err := offline_database_list_regions(&db)
		defer offline_regions_destroy(&regions)
		expect_ok(t, list_err)
		testing.expect_value(t, len(regions), 3)
		contains := false
		for &listed in regions {
			contains ||= offline_region_equal(&listed, &existing)
		}
		testing.expect(t, contains)
		for &merged_region in merged {
			status := completed_status(t, &db, merged_region.id)
			testing.expectf(
				t,
				status.completed_resource_count == 2 && status.completed_tile_count == 1,
				"region %s: %v",
				string(merged_region.metadata[:]),
				status,
			)
		}
		// Resources of no region stay behind.
		ambient := [?]Resource{tile("https://example.com/ambient", 0, 0, 0), style("https://example.com/ambient")}
		for &resource in ambient {
			_, _, held := offline_database_check_region_resource(&db, &resource)
			testing.expectf(t, !held, "%v", resource.kind)
		}
	}

	@(test)
	storage__tests__offline_database__merging_keeps_the_newer_copy_of_a_regions_resource :: proc(t: ^testing.T) {
		testkit.begin(t)
		// The modification times of the main copy and the side's, and the copy
		// that stays.
		Case :: struct {
			main_modified, side_modified: i64,
			kept:                         string,
		}
		for c in ([]Case{{100, 200, "side"}, {200, 100, "main"}}) {
			main := temp_path("offline.db")
			defer temp_path_destroy(&main)
			side_path := temp_path_sibling(&main, "side.db")
			resources := [?]Resource{tile("https://example.com/shared", 0, 0, 0), style("https://example.com/shared")}
			Database :: struct {
				path:     string,
				modified: i64,
				data:     string,
			}
			for d in ([]Database{{main.path, c.main_modified, "main"}, {side_path, c.side_modified, "side"}}) {
				db := offline_database_make(d.path)
				defer offline_database_destroy(&db)
				definition := pyramid(5.0, 6.0, true)
				name := "region"
				region, err := offline_database_create_region(&db, &definition, transmute([]u8)name)
				defer offline_region_destroy(&region)
				expect_ok(t, err)
				for resource in resources {
					response := with_data(bytes_(d.data))
					response.modified = at(d.modified)
					put_region_resource(&db, region.id, resource, response)
				}
			}

			db := offline_database_make(main.path)
			defer offline_database_destroy(&db)
			merged, err := offline_database_merge_database(&db, side_path)
			defer offline_regions_destroy(&merged)
			expect_ok(t, err)
			testing.expect_value(t, len(merged), 1)
			expect_region_count(t, &db, 1, "the same region")
			for &resource in resources {
				stored, _, ok := offline_database_region_resource(&db, &resource)
				defer response_destroy(&stored)
				testing.expectf(t, ok, "%d and %d: %v", c.main_modified, c.side_modified, resource.kind)
				expect_data(t, response_data(&stored), c.kept)
			}
		}
	}

	@(test)
	storage__tests__offline_database__merging_a_file_of_no_database_of_this_schema_fails :: proc(t: ^testing.T) {
		testkit.begin(t)
		cases := [?]Setup {
			{"an empty file", proc(t: ^testing.T, path: string) {write_file(t, path, "")}},
			{"no file", proc(t: ^testing.T, path: string) {}},
			{"a corrupt database", proc(t: ^testing.T, path: string) {copy_fixture(t, "corrupt-immediate.db", path)}},
			{"an older schema", proc(t: ^testing.T, path: string) {copy_fixture(t, "v5.db", path)}},
		}
		for c in cases {
			side := temp_path("side.db")
			defer temp_path_destroy(&side)
			c.setup(t, side.path)
			db := offline_database_make(":memory:")
			defer offline_database_destroy(&db)
			merged, err := offline_database_merge_database(&db, side.path)
			defer offline_regions_destroy(&merged)
			testing.expectf(t, err != nil, "%s", c.case_)
			expect_regions(t, &db, {}, c.case_)
			assert_usable(t, &db)
		}
	}

	@(test)
	storage__tests__offline_database__resetting_starts_an_empty_database :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := temp_path("offline.db")
		defer temp_path_destroy(&path)
		db := offline_database_make(path.path)
		defer offline_database_destroy(&db)
		region := region(t, &db, world())
		defer offline_region_destroy(&region)
		put(&db, style("https://example.com/style"), with_data(bytes_("data")))

		expect_ok(t, offline_database_reset_database(&db))
		expect_regions(t, &db, {})
		testing.expect(t, !has(&db, style("https://example.com/style")))
		assert_usable(t, &db)
	}

	@(test)
	storage__tests__offline_database__resetting_a_database_in_memory_deletes_no_file :: proc(t: ^testing.T) {
		testkit.begin(t)
		for path in ([]string{":memory:", "file::memory:", "file::memory:?cache=shared", "file:reset-test?mode=memory"}) {
			// A file at the path, relative to the working directory, that isn't
			// the database. Skipped where the directory is read-only, or the
			// name isn't a file name.
			decoy := os.write_entire_file(path, "unrelated file") == nil

			db := offline_database_make(path)
			defer offline_database_destroy(&db)
			put(&db, style("https://example.com/style"), with_data(bytes_("data")))
			expect_ok(t, offline_database_reset_database(&db))
			testing.expectf(t, !has(&db, style("https://example.com/style")), "%s", path)
			if decoy {
				text, err := os.read_entire_file(path, context.temp_allocator)
				testing.expectf(t, err == nil && string(text) == "unrelated file", "%s", path)
				os.remove(path)
			}
		}
	}

	@(test)
	storage__tests__offline_database__a_read_only_database_refuses_writes :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := temp_path("offline.db")
		defer temp_path_destroy(&path)
		db := offline_database_make(path.path)
		defer offline_database_destroy(&db)
		resource := style("http://example.com/")

		offline_database_reopen_database_read_only(&db, true)
		expect_put(t, &db, resource, with_data(bytes_("success")), false, 0)
		testing.expect(t, offline_database_clear_ambient_cache(&db) != nil)
		definition := world()
		refused, err := offline_database_create_region(&db, &definition, nil)
		defer offline_region_destroy(&refused)
		testing.expect(t, err != nil)

		offline_database_reopen_database_read_only(&db, false)
		expect_put(t, &db, resource, with_data(bytes_("success")), true, 7)
		expect_stored(t, &db, resource, "success")
	}
}

when HAS_CACHE_DATABASE {
	accessed :: proc(t: ^testing.T, path, table: string, loc := #caller_location) -> i64 {
		return query(t, i64, path, fmt.tprintf("SELECT accessed FROM %s", table), loc)
	}

	// Checks that both tables' `accessed` times moved past 100.
	expect_accessed_after_100 :: proc(t: ^testing.T, path: string, loc := #caller_location) {
		for table in ([]string{"resources", "tiles"}) {
			at_ := accessed(t, path, table, loc)
			testing.expectf(t, at_ > 100, "%s: %d", table, at_, loc = loc)
		}
	}

	// A database at a fresh path with a style and a tile in its ambient cache,
	// each last accessed at time 100. The caller owns the path and the database,
	// which it destroys first.
	with_cached_resources :: proc(
		t: ^testing.T,
		loc := #caller_location,
	) -> (
		path: Temp_Path,
		db: Offline_Database,
		resources: [2]Resource,
	) {
		path = temp_path("offline.db")
		db = offline_database_make(path.path)
		resources = {style("https://example.com/style"), tile("https://example.com/{z}/{x}/{y}", 0, 0, 0)}
		for resource in resources {
			put(&db, resource, with_data(bytes_("first")))
		}
		sql(t, path.path, "UPDATE resources SET accessed = 100; UPDATE tiles SET accessed = 100", loc)
		return path, db, resources
	}

	// A trigger that fails each update of `table`'s `accessed` times.
	fail_accessed_updates :: proc(t: ^testing.T, path, table: string, loc := #caller_location) {
		sql(
			t,
			path,
			fmt.tprintf(
				"CREATE TRIGGER fail_touch BEFORE UPDATE OF accessed ON %s " +
				"BEGIN SELECT RAISE(ABORT, 'injected failure'); END",
				table,
			),
			loc,
		)
	}

	stop_failing :: proc(t: ^testing.T, path: string, loc := #caller_location) {
		sql(t, path, "DROP TRIGGER fail_touch", loc)
	}

	// A count that a callback shares with its test.
	Shared_Hits :: struct {
		using arc: support.Arc,
		hits:      int, // atomic
	}

	// An accessed callback that counts its calls in `hits`, of which it holds a
	// reference.
	counting_callback :: proc(hits: ^Shared_Hits) -> support.Closure(proc(env: rawptr)) {
		counter := support.arc_clone(hits)
		return support.closure_create(counter, proc(env: rawptr) {
			sync.atomic_add_explicit(&(^^Shared_Hits)(env)^.hits, 1, .Relaxed)
		}, proc(env: ^^Shared_Hits) {
			support.arc_release(env^)
		})
	}

	@(test)
	storage__tests__offline_database__cache_hits_write_their_accessed_times_in_one_flush :: proc(t: ^testing.T) {
		testkit.begin(t)
		path, db, resources := with_cached_resources(t)
		defer temp_path_destroy(&path)
		defer offline_database_destroy(&db)
		hits := support.arc_create(Shared_Hits{})
		defer support.arc_release(hits)
		offline_database_set_accessed_callback(&db, counting_callback(hits))

		style_, tile_ := resources[0], resources[1]
		for resource in ([]Resource{style_, style_, tile_, tile_}) {
			testing.expect(t, has(&db, resource))
		}
		{
			stored, _, ok := offline_database_region_resource(&db, &style_)
			defer response_destroy(&stored)
			testing.expect(t, ok)
		}
		testing.expect(t, !has(&db, style("not-cached")))

		// Each hit asks for a flush; the rows wait once each, unwritten.
		testing.expect_value(t, sync.atomic_load_explicit(&hits.hits, .Relaxed), 5)
		testing.expect_value(t, offline_database_pending_accessed_count(&db), 2)
		testing.expect_value(t, accessed(t, path.path, "resources"), 100)
		testing.expect_value(t, accessed(t, path.path, "tiles"), 100)
		testing.expect(t, offline_database_flush_accessed(&db))
		testing.expect_value(t, offline_database_pending_accessed_count(&db), 0)
		expect_accessed_after_100(t, path.path)
	}

	@(test)
	storage__tests__offline_database__a_failed_flush_writes_nothing_and_keeps_the_hits_for_the_next :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		path, db, resources := with_cached_resources(t)
		defer temp_path_destroy(&path)
		defer offline_database_destroy(&db)
		fail_accessed_updates(t, path.path, "tiles")
		for resource in resources {
			testing.expect(t, has(&db, resource))
		}

		testing.expect(t, !offline_database_flush_accessed(&db))
		testing.expect_value(t, offline_database_pending_accessed_count(&db), 2)
		// The resources' update ran first, and rolled back with the tiles'.
		testing.expect_value(t, accessed(t, path.path, "resources"), 100)
		testing.expect_value(t, accessed(t, path.path, "tiles"), 100)

		stop_failing(t, path.path)
		testing.expect(t, offline_database_flush_accessed(&db))
		testing.expect_value(t, offline_database_pending_accessed_count(&db), 0)
		expect_accessed_after_100(t, path.path)
	}

	@(test)
	storage__tests__offline_database__a_flush_keeps_a_newer_accessed_time_and_runs_before_going_read_only :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		path, db, resources := with_cached_resources(t)
		defer temp_path_destroy(&path)
		defer offline_database_destroy(&db)
		style_ := resources[0]
		testing.expect(t, has(&db, style_))
		sql(t, path.path, "UPDATE resources SET accessed = 4102444800")
		testing.expect(t, offline_database_flush_accessed(&db))
		testing.expect_value(t, accessed(t, path.path, "resources"), 4_102_444_800)

		sql(t, path.path, "UPDATE resources SET accessed = 100")
		testing.expect(t, has(&db, style_))
		offline_database_reopen_database_read_only(&db, true)
		testing.expect_value(t, offline_database_pending_accessed_count(&db), 0)
		testing.expect(t, accessed(t, path.path, "resources") > 100)
		// Read-only, hits wait for nothing.
		testing.expect(t, has(&db, style_))
		testing.expect_value(t, offline_database_pending_accessed_count(&db), 0)
	}

	@(test)
	storage__tests__offline_database__clearing_the_ambient_cache_drops_its_pending_hits :: proc(t: ^testing.T) {
		testkit.begin(t)
		path, db, resources := with_cached_resources(t)
		defer temp_path_destroy(&path)
		defer offline_database_destroy(&db)
		style_ := resources[0]
		testing.expect(t, has(&db, style_))
		testing.expect_value(t, offline_database_pending_accessed_count(&db), 1)
		expect_ok(t, offline_database_clear_ambient_cache(&db))
		testing.expect_value(t, offline_database_pending_accessed_count(&db), 0)
		testing.expect(t, !has(&db, style_))
		testing.expect(t, offline_database_flush_accessed(&db))
	}

	@(test)
	storage__tests__offline_database__changing_the_path_or_closing_flushes_the_pending_hits :: proc(t: ^testing.T) {
		testkit.begin(t)
		path, db, resources := with_cached_resources(t)
		defer temp_path_destroy(&path)
		defer offline_database_destroy(&db)
		style_ := resources[0]
		testing.expect(t, has(&db, style_))
		offline_database_change_path(&db, ":memory:")
		testing.expect_value(t, offline_database_pending_accessed_count(&db), 0)
		testing.expect(t, accessed(t, path.path, "resources") > 100)
		testing.expect(t, !has(&db, style_))
		offline_database_destroy(&db)

		sql(t, path.path, "UPDATE resources SET accessed = 100")
		db = offline_database_make(path.path)
		testing.expect(t, has(&db, style_))
		offline_database_destroy(&db)
		testing.expect(t, accessed(t, path.path, "resources") > 100)
	}

	@(test)
	storage__tests__offline_database__pending_hits_are_bounded_while_flushes_fail :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := temp_path("offline.db")
		defer temp_path_destroy(&path)
		db := offline_database_make(path.path)
		defer offline_database_destroy(&db)
		sql(
			t,
			path.path,
			"WITH RECURSIVE sequence(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM sequence WHERE n<4100) " +
			"INSERT INTO resources(url,kind,accessed) SELECT 'key-'||n,2,100 FROM sequence",
		)
		fail_accessed_updates(t, path.path, "resources")
		for i in 1 ..= 4100 {
			resource := resource_make(.Source, fmt.tprintf("key-%d", i), context.temp_allocator)
			testing.expectf(t, has(&db, resource), "%s", resource.url)
		}
		testing.expect_value(t, offline_database_pending_accessed_count(&db), 4096)

		stop_failing(t, path.path)
		testing.expect(t, offline_database_flush_accessed(&db))
		testing.expect_value(t, offline_database_pending_accessed_count(&db), 0)
	}

	@(test)
	storage__tests__offline_database__pending_hits_count_in_the_eviction_that_a_put_makes :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := temp_path("offline.db")
		defer temp_path_destroy(&path)
		db := offline_database_make(path.path)
		defer offline_database_destroy(&db)
		sql(
			t,
			path.path,
			"WITH RECURSIVE sequence(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM sequence WHERE n<60) " +
			"INSERT INTO resources(url,kind,accessed,data) SELECT 'evict-'||n,2,n,randomblob(1024) FROM sequence",
		)
		expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, 100_000))
		// The oldest by its stored time, and the newest by its pending one.
		recent := resource_make(.Source, "evict-1", context.temp_allocator)
		testing.expect(t, has(&db, recent))
		incoming := resource_make(.Source, "evict-incoming", context.temp_allocator)
		response := with_data(incompressible(50_000, context.temp_allocator))

		// A put that fails keeps the hit waiting.
		sql(
			t,
			path.path,
			"CREATE TRIGGER fail_insert BEFORE INSERT ON resources WHEN NEW.url='evict-incoming' " +
			"BEGIN SELECT RAISE(ABORT,'injected insertion failure'); END",
		)
		inserted, _ := put(&db, incoming, response)
		testing.expect(t, !inserted)
		testing.expect_value(t, offline_database_pending_accessed_count(&db), 1)
		testing.expect_value(t, accessed(t, path.path, "resources"), 1)

		sql(t, path.path, "DROP TRIGGER fail_insert")
		inserted, _ = put(&db, incoming, response)
		testing.expect(t, inserted)
		testing.expect_value(t, offline_database_pending_accessed_count(&db), 0)
		testing.expect(t, has(&db, recent))
		testing.expect(t, !has(&db, resource_make(.Source, "evict-2", context.temp_allocator)))
		expect_stored(t, &db, incoming, string(response_data(&response).bytes[:]))
	}

	@(test)
	storage__tests__offline_database__a_failed_flush_stops_neither_a_resize_nor_a_region_deletion :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		{
			// A resize to nothing evicts the hit's resource.
			path, db, resources := with_cached_resources(t)
			defer temp_path_destroy(&path)
			defer offline_database_destroy(&db)
			style_ := resources[0]
			testing.expect(t, has(&db, style_))
			fail_accessed_updates(t, path.path, "resources")
			expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, 0))
			testing.expect(t, !has(&db, style_))
			testing.expect_value(t, offline_database_pending_accessed_count(&db), 1)
			stop_failing(t, path.path)
			testing.expect(t, offline_database_flush_accessed(&db))
		}

		// Deleting the region evicts its tile, as the ambient cache holds
		// nothing.
		path := temp_path("offline.db")
		defer temp_path_destroy(&path)
		db := offline_database_make(path.path)
		defer offline_database_destroy(&db)
		expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, 0))
		region := region(t, &db, pyramid(5.0, 6.0, true))
		defer offline_region_destroy(&region)
		tile_ := tile("https://example.com/{z}/{x}/{y}", 0, 0, 0)
		put_region_resource(&db, region.id, tile_, with_data(bytes_("first")))
		{
			stored, _, ok := offline_database_region_resource(&db, &tile_)
			defer response_destroy(&stored)
			testing.expect(t, ok)
		}
		fail_accessed_updates(t, path.path, "tiles")
		expect_ok(t, offline_database_delete_region(&db, &region))
		expect_regions(t, &db, {})
		testing.expect(t, !has(&db, tile_))
		testing.expect_value(t, offline_database_pending_accessed_count(&db), 1)
		stop_failing(t, path.path)
		testing.expect(t, offline_database_flush_accessed(&db))
		testing.expect_value(t, offline_database_pending_accessed_count(&db), 0)
	}

	@(test)
	storage__tests__offline_database__an_oversized_response_leaves_cached_copies_alone :: proc(t: ^testing.T) {
		testkit.begin(t)
		db := offline_database_make(":memory:")
		defer offline_database_destroy(&db)
		expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, 100 * 1024))
		small := style("https://example.com/small")
		inserted, _ := put(&db, small, with_data(incompressible(1024, context.temp_allocator)))
		testing.expect(t, inserted)
		inserted, _ = put(
			&db,
			style("https://example.com/big"),
			with_data(incompressible(110 * 1024, context.temp_allocator)),
		)
		testing.expect(t, !inserted)
		testing.expect(t, has(&db, small))
	}

	@(test)
	storage__tests__offline_database__shrinking_the_cache_releases_enough_space_across_batches :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := temp_path("offline.db")
		defer temp_path_destroy(&path)
		db := offline_database_make(path.path)
		defer offline_database_destroy(&db)
		sql(
			t,
			path.path,
			"WITH RECURSIVE sequence(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM sequence WHERE n<150)\n" +
			"INSERT INTO resources(url,kind,accessed,data) SELECT 'evict-'||n,2,n,zeroblob(32768) FROM sequence",
		)
		expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, 1024 * 1024))
		left := query(t, i64, path.path, "SELECT coalesce(sum(length(data)), 0) FROM resources")
		testing.expectf(t, left <= 1024 * 1024, "%d bytes left", left)
	}

	// The database owns its accessed callback: replacing it and destroying the
	// database each release one, once.
	@(test)
	port__storage__offline_database__the_accessed_callback_is_released_when_replaced_and_with_the_database :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		hits := support.arc_create(Shared_Hits{})
		defer support.arc_release(hits)
		db := offline_database_make(":memory:")
		offline_database_set_accessed_callback(&db, counting_callback(hits))
		testing.expect_value(t, support.arc_strong_count(hits), 2)
		offline_database_set_accessed_callback(&db, counting_callback(hits))
		testing.expect_value(t, support.arc_strong_count(hits), 2)
		offline_database_destroy(&db)
		testing.expect_value(t, support.arc_strong_count(hits), 1)
		offline_database_destroy(&db)
		testing.expect_value(t, support.arc_strong_count(hits), 1)
	}

	// The errors' texts, their conversions and their clones.
	@(test)
	port__storage__offline_database__errors_format_convert_and_clone :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			error: Database_Error,
			text:  string,
			kind:  mln_style.Error_Kind,
		}
		for c in ([]Case{{Database_Error_Sqlite{code = 11, message = "malformed"}, "malformed", .Failed}, {Database_Error_Io{code = 13, message = "Could not delete file x: y"}, "Could not delete file x: y", .Failed}, {Database_Error_Failed("failed"), "failed", .Failed}, {Database_Error_Invalid_Argument("invalid"), "invalid", .Invalid_Argument}, {Database_Error_Region_Not_Found(7), "no offline region has ID 7", .Not_Found}}) {
			testing.expect_value(t, error_text(c.error), c.text)
			error := error_from_database_error(c.error)
			if testing.expect(t, error != nil) {
				testing.expect_value(t, error.kind, c.kind)
				testing.expect_value(t, error.message, c.text)
			}
			clone := database_error_clone(c.error)
			testing.expect_value(t, error_text(clone), c.text)
			database_error_destroy(&clone)
			testing.expect(t, clone == nil)
			database_error_destroy(&clone)
		}
		testing.expect(t, error_from_database_error(nil) == nil)
		testing.expect(t, database_error_clone(nil) == nil)
		testing.expect(t, database_error_from_error(nil) == nil)
		testing.expect(t, database_error_from_from_sql_error(nil) == nil)
		testing.expect(t, database_error_from_style_error(nil) == nil)

		// An error that isn't SQLite's own has the code `SQLITE_ERROR`.
		no_rows, is_sqlite := database_error_from_error(
			rusqlite.Error_Query_Returned_No_Rows{},
		).(Database_Error_Sqlite)
		testing.expect(t, is_sqlite && no_rows.code == 1 && no_rows.message == "Query returned no rows")
		invalid, is_invalid := database_error_from_style_error(
			mln_style.error_invalid_argument("invalid"),
		).(Database_Error_Invalid_Argument)
		testing.expect(t, is_invalid && string(invalid) == "invalid")
	}

	// Empty metadata is stored as NULL, which a merge compares with `IS`, and
	// reads back as empty.
	@(test)
	port__storage__offline_database__empty_metadata_is_stored_as_null :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := temp_path("offline.db")
		defer temp_path_destroy(&path)
		db := offline_database_make(path.path)
		defer offline_database_destroy(&db)
		region := region(t, &db, world())
		defer offline_region_destroy(&region)
		testing.expect_value(t, query(t, string, path.path, "SELECT typeof(description) FROM regions"), "null")
		{
			updated, err := offline_database_update_metadata(&db, region.id, {1})
			defer delete(updated)
			expect_ok(t, err)
		}
		testing.expect_value(t, query(t, string, path.path, "SELECT typeof(description) FROM regions"), "blob")
		{
			updated, err := offline_database_update_metadata(&db, region.id, {})
			defer delete(updated)
			expect_ok(t, err)
		}
		testing.expect_value(t, query(t, string, path.path, "SELECT typeof(description) FROM regions"), "null")
		expect_regions(t, &db, {&region})
	}
}

when HAS_CACHE_DATABASE {
	OPERATION_FAILED :: "Offline database operation failed"

	// A file that can't be deleted, such as one in a directory that the app
	// may not change, is reported with the OS's error; one that is gone is
	// not.
	@(test)
	port__storage__offline_database__deleting_the_file_reports_the_oss_error :: proc(t: ^testing.T) {
		testkit.begin(t)
		{
			// It never opened: the path is a directory's.
			path := temp_path("offline.db")
			defer temp_path_destroy(&path)
			testing.expect(t, os.make_directory(path.path) == nil)
			db := offline_database_make(path.path)
			defer offline_database_destroy(&db)
			error, is_io := offline_database_reset_database(&db).(Database_Error_Io)
			testing.expect(t, is_io)
			// What unlinking a directory gives.
			when ODIN_OS == .Windows {
				code, reason := i32(win32.ERROR_ACCESS_DENIED), "Access is denied."
			} else when ODIN_OS == .Linux {
				code, reason := i32(posix.Errno.EISDIR), "Is a directory"
			} else {
				code, reason := i32(posix.Errno.EPERM), "Operation not permitted"
			}
			testing.expect_value(t, error.code, code)
			want := fmt.tprintf("Could not delete file %s: %s", path.path, reason)
			testing.expect_value(t, error.message, want)
		}
		// Windows doesn't delete the file while SQLite has it open.
		if ODIN_OS != .Windows {
			path := temp_path("offline.db")
			defer temp_path_destroy(&path)
			db := offline_database_make(path.path)
			defer offline_database_destroy(&db)
			testing.expect(t, os.remove(path.path) == nil)
			expect_ok(t, offline_database_reset_database(&db))
			assert_usable(t, &db)
		}
		// A file that is no database, which opening it would replace, where nobody
		// can remove a file: root always can.
		removable := false
		when ODIN_OS != .Windows {
			removable = posix.geteuid() == 0
		}
		if !removable {
			path := temp_path("offline.db")
			defer temp_path_destroy(&path)
			write_file(t, path.path, "this is an invalid file")
			when ODIN_OS == .Windows {
				DENIED :: i64(win32.ERROR_SHARING_VIOLATION)
				holder := win32.CreateFileW(
					win32.utf8_to_wstring(path.path),
					win32.FILE_GENERIC_READ,
					win32.FILE_SHARE_READ | win32.FILE_SHARE_WRITE,
					nil,
					win32.OPEN_EXISTING,
					win32.FILE_ATTRIBUTE_NORMAL,
					nil,
				)
				testing.expect(t, holder != win32.INVALID_HANDLE_VALUE)
			} else {
				DENIED :: i64(posix.Errno.EACCES)
				dir := strings.clone_to_cstring(path.dir, context.temp_allocator)
				posix.chmod(dir, {.IRUSR, .IXUSR})
			}
			logs := support.capture_make(.Error)
			defer support.capture_destroy(&logs)
			{
				subscriber := support.capture_subscriber(&logs)
				context.logger = support.subscriber_logger(&subscriber)
				db := offline_database_make(path.path)
				offline_database_destroy(&db)
			}
			when ODIN_OS == .Windows {
				win32.CloseHandle(holder)
			} else {
				posix.chmod(dir, {.IRUSR, .IWUSR, .IXUSR})
			}
			if testing.expect_value(t, len(logs.events), 2) {
				testing.expect(t, logs.events[0].fields[0].value == i64(26), "SQLITE_NOTADB")
				testing.expect(t, logs.events[1].fields[0].value == DENIED)
				testing.expect(t, logs.events[1].fields[1].value == support.Str("open database"))
			}
			text, _ := os.read_entire_file(path.path, context.temp_allocator)
			testing.expect_value(t, string(text), "this is an invalid file")
		}
	}

	// Closing drops the hits that it can't write, and the ambient cache's size,
	// neither of which holds for the next database.
	@(test)
	port__storage__offline_database__the_next_database_starts_without_the_lasts_state :: proc(t: ^testing.T) {
		testkit.begin(t)
		for reset in ([]bool{false, true}) {
			path, db, resources := with_cached_resources(t)
			defer temp_path_destroy(&path)
			defer offline_database_destroy(&db)
			testing.expect(t, has(&db, resources[0]))
			testing.expect_value(t, offline_database_pending_accessed_count(&db), 1)
			testing.expect(t, db.current_ambient_cache_size != nil)
			if reset {
				expect_ok(t, offline_database_reset_database(&db))
			} else {
				fail_accessed_updates(t, path.path, "resources")
				offline_database_change_path(&db, ":memory:")
			}
			testing.expectf(t, offline_database_pending_accessed_count(&db) == 0, "reset: %v", reset)
			testing.expectf(t, db.current_ambient_cache_size == nil, "reset: %v", reset)
		}
	}

	// With no room in the ambient cache, the database still serves its regions'
	// resources.
	@(test)
	port__storage__offline_database__a_region_is_served_without_an_ambient_cache :: proc(t: ^testing.T) {
		testkit.begin(t)
		db := offline_database_make(":memory:")
		defer offline_database_destroy(&db)
		expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, 0))
		region := region(t, &db, world())
		defer offline_region_destroy(&region)
		put_region_resource(&db, region.id, style("https://example.com/style"), with_data(bytes_("data")))
		expect_stored(t, &db, style("https://example.com/style"), "data")
	}

	// A read-only database neither replaces nor changes its file: not a corrupt
	// one, not to reset it, and not to add the indexes that an earlier release
	// left out, without which it still reads the ambient cache's size. It opens
	// a URI, and asks for no flush of its hits.
	@(test)
	port__storage__offline_database__a_read_only_database_leaves_its_file_alone :: proc(t: ^testing.T) {
		testkit.begin(t)
		READ_ONLY :: "Cannot modify database in read-only mode"
		{
			path := copy_of(t, "corrupt-immediate.db")
			defer temp_path_destroy(&path)
			before, _ := os.read_entire_file(path.path, context.temp_allocator)
			db := offline_database_open(path.path, true)
			defer offline_database_destroy(&db)
			regions, err := offline_database_list_regions(&db)
			defer offline_regions_destroy(&regions)
			testing.expect(t, err != nil)
			testing.expect_value(t, error_text(offline_database_reset_database(&db)), READ_ONLY)
			after, _ := os.read_entire_file(path.path, context.temp_allocator)
			testing.expect(t, len(before) > 0 && slice.equal(before, after))
		}

		path, writer, resources := with_cached_resources(t)
		defer temp_path_destroy(&path)
		offline_database_destroy(&writer)
		sql(t, path.path, "DROP INDEX tiles_size_1; DROP INDEX resources_size_1")
		hits := support.arc_create(Shared_Hits{})
		defer support.arc_release(hits)
		db := offline_database_open(strings.concatenate({"file:", path.path}, context.temp_allocator), true)
		defer offline_database_destroy(&db)
		offline_database_set_accessed_callback(&db, counting_callback(hits))
		testing.expect(t, has(&db, resources[0]))
		testing.expect_value(t, sync.atomic_load_explicit(&hits.hits, .Relaxed), 0)
		size, err := offline_database_ambient_cache_size(&db)
		expect_ok(t, err)
		testing.expect_value(t, size, 2 * (5 + 32) + u64(len(resources[0].url)) + 31)
		testing.expect_value(t, size_indexes(t, path.path), "")
		testing.expect_value(t, error_text(offline_database_invalidate_ambient_cache(&db)), READ_ONLY)
	}

	// Opening a database brings it to the schema's version and its vacuuming,
	// drops the table of the oldest caches, and changes nothing in a current
	// one.
	@(test)
	port__storage__offline_database__opening_migrates_once :: proc(t: ^testing.T) {
		testkit.begin(t)
		{
			path := copy_of(t, "v2.db")
			defer temp_path_destroy(&path)
			db := offline_database_make(path.path)
			offline_database_destroy(&db)
			testing.expect_value(t, query(t, i64, path.path, "PRAGMA user_version"), 6)
			testing.expect_value(t, query(t, i64, path.path, "PRAGMA auto_vacuum"), 2)
		}

		path := temp_path("offline.db")
		defer temp_path_destroy(&path)
		sql(t, path.path, "PRAGMA auto_vacuum = 1; CREATE TABLE http_cache (id INTEGER); PRAGMA user_version = 1")
		{
			db := offline_database_make(path.path)
			offline_database_destroy(&db)
		}
		testing.expect_value(t, query(t, i64, path.path, "PRAGMA user_version"), 6)
		testing.expect_value(t, query(t, i64, path.path, "PRAGMA auto_vacuum"), 2)
		tables := query(t, i64, path.path, "SELECT COUNT(*) FROM sqlite_master WHERE name = 'http_cache'")
		testing.expect_value(t, tables, 0)

		logs := support.capture_make()
		defer support.capture_destroy(&logs)
		subscriber := support.capture_subscriber(&logs)
		context.logger = support.subscriber_logger(&subscriber)
		db := offline_database_make(path.path)
		defer offline_database_destroy(&db)
		testing.expectf(t, len(logs.events) == 0, "%v", logs.events)
	}

	// An earlier size index is dropped whatever its name holds.
	@(test)
	port__storage__offline_database__a_stale_index_with_a_quote_in_its_name_is_dropped :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := temp_path("offline.db")
		defer temp_path_destroy(&path)
		db := offline_database_make(path.path)
		defer offline_database_destroy(&db)
		sql(t, path.path, `CREATE INDEX "tiles_size""0" ON tiles (z)`)
		put(&db, style("https://example.com/style"), with_data(bytes_("data")))
		testing.expect_value(t, size_indexes(t, path.path), "resources_size_1 tiles_size_1")
	}

	// A response is stored only with a page to spare.
	@(test)
	port__storage__offline_database__a_put_leaves_a_page_free :: proc(t: ^testing.T) {
		testkit.begin(t)
		db := offline_database_make(":memory:")
		defer offline_database_destroy(&db)
		page_size, err := offline_database_pragma_i64(&db, "PRAGMA page_size")
		expect_ok(t, err)
		expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, u64(page_size) + 1000))
		too_large := with_data(incompressible(1001, context.temp_allocator))
		expect_put(t, &db, style("https://example.com/style"), too_large, false, 0)
		fits := with_data(incompressible(1000, context.temp_allocator))
		expect_put(t, &db, style("https://example.com/style"), fits, true, 1000)
	}

	// Hits that a failed put wrote in its transaction still wait after a later
	// put that wrote none.
	@(test)
	port__storage__offline_database__a_put_without_eviction_keeps_the_hits_waiting :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := temp_path("offline.db")
		defer temp_path_destroy(&path)
		db := offline_database_make(path.path)
		defer offline_database_destroy(&db)
		sql(
			t,
			path.path,
			"WITH RECURSIVE sequence(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM sequence WHERE n<60) " +
			"INSERT INTO resources(url,kind,accessed,data) SELECT 'evict-'||n,2,n,randomblob(1024) FROM sequence;" +
			"CREATE TRIGGER fail_insert BEFORE INSERT ON resources WHEN NEW.url='incoming' " +
			"BEGIN SELECT RAISE(ABORT,'injected insertion failure'); END",
		)
		expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, 100_000))
		testing.expect(t, has(&db, style("evict-1")))
		inserted, _ := put(&db, style("incoming"), with_data(incompressible(50_000, context.temp_allocator)))
		testing.expect(t, !inserted)
		testing.expect(t, db.pending_applied_for_eviction)
		put(&db, style("evict-2"), response_not_modified(context.temp_allocator))
		testing.expect_value(t, offline_database_pending_accessed_count(&db), 1)
	}

	// A resize that fails keeps the limit, and the ambient cache in use.
	@(test)
	port__storage__offline_database__a_failed_resize_keeps_the_limit :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := temp_path("offline.db")
		defer temp_path_destroy(&path)
		db := offline_database_make(path.path)
		defer offline_database_destroy(&db)
		// It takes pages of its own, which the cache's size counts.
		resource := style("https://example.com/style")
		put(&db, resource, with_data(incompressible(64 * 1024, context.temp_allocator)))
		sql(
			t,
			path.path,
			"CREATE TRIGGER fail_delete BEFORE DELETE ON resources BEGIN SELECT RAISE(ABORT, 'injected failure'); END",
		)
		testing.expect_value(
			t,
			error_text(offline_database_set_maximum_ambient_cache_size(&db, 0)),
			"injected failure",
		)
		testing.expect_value(t, db.maximum_ambient_cache_size, DEFAULT_MAX_CACHE_SIZE)
		testing.expect(t, has(&db, resource))
	}

	// After a flush of a full queue fails, reads leave the next one to the
	// owner.
	@(test)
	port__storage__offline_database__a_full_queue_is_not_flushed_again_by_each_read :: proc(t: ^testing.T) {
		testkit.begin(t)
		path, db, resources := with_cached_resources(t)
		defer temp_path_destroy(&path)
		defer offline_database_destroy(&db)
		fail_accessed_updates(t, path.path, "resources")
		for i in 1 ..< i64(MAX_PENDING_ACCESSED) {
			mln_style.sorted_map_insert(&db.pending_resource_accessed, 1000 + i, 1)
		}
		logs := log_capture_make()
		defer log_capture_destroy(&logs)
		context.logger = logs.logger
		for _ in 0 ..< 3 {
			testing.expect(t, has(&db, resources[0]))
		}
		testing.expect_value(t, offline_database_pending_accessed_count(&db), MAX_PENDING_ACCESSED)
		line := OPERATION_FAILED + " code=19 action=flush accessed timestamps error=injected failure"
		testing.expect_value(t, log_capture_count(&logs, .Warn, LOG_TARGET_DATABASE, line), 1)
		testing.expect_value(t, log_capture_unchecked_count(&logs), 0)
		stop_failing(t, path.path)
	}

	// A resource is stored with its kind, by the numbers of MapLibre Native's
	// databases.
	@(test)
	port__storage__offline_database__a_resource_is_stored_with_its_kind :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := temp_path("offline.db")
		defer temp_path_destroy(&path)
		db := offline_database_make(path.path)
		defer offline_database_destroy(&db)
		for kind in ([]Kind{.Style, .Source, .Glyphs, .Sprite_Image, .Sprite_JSON, .Image}) {
			resource := resource_make(kind, fmt.tprintf("https://example.com/%d", int(kind)), context.temp_allocator)
			put(&db, resource, with_data(bytes_("data")))
		}
		kinds := query(
			t,
			string,
			path.path,
			"SELECT GROUP_CONCAT(kind, ' ') FROM (SELECT kind FROM resources ORDER BY id)",
		)
		testing.expect_value(t, kinds, "1 2 4 5 6 7")
	}

	// A region whose definition can't be read is left out of the list, and logged,
	// and fails when asked for.
	@(test)
	port__storage__offline_database__a_malformed_region_is_left_out_of_the_list :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := temp_path("offline.db")
		defer temp_path_destroy(&path)
		db := offline_database_make(path.path)
		defer offline_database_destroy(&db)
		sql(t, path.path, "INSERT INTO regions(id, definition, description) VALUES(7, '{}', x'01')")
		readable := region(t, &db, world())
		defer offline_region_destroy(&readable)

		logs := log_capture_make()
		defer log_capture_destroy(&logs)
		context.logger = logs.logger
		expect_regions(t, &db, {&readable})
		line := "Skipping a malformed offline region error=Malformed offline region definition"
		testing.expect_value(t, log_capture_count(&logs, .Error, LOG_TARGET_GENERAL, line), 1)

		malformed, ok, err := offline_database_region(&db, 7)
		defer offline_region_destroy(&malformed)
		testing.expect(t, !ok)
		testing.expect_value(t, error_text(err), "Malformed offline region definition")
		_, is_failed := err.(Database_Error_Failed)
		testing.expect(t, is_failed)
	}

	// A merge that fails says why, and lets go of the other database, so that
	// the next can merge.
	@(test)
	port__storage__offline_database__a_failed_merge_detaches_the_other_database :: proc(t: ^testing.T) {
		testkit.begin(t)
		main := temp_path("main.db")
		defer temp_path_destroy(&main)
		db := offline_database_make(main.path)
		defer offline_database_destroy(&db)
		older := temp_path_sibling(&main, "older.db")
		copy_fixture(t, "v5.db", older)
		failed, err := offline_database_merge_database(&db, older)
		defer offline_regions_destroy(&failed)
		testing.expect_value(t, error_text(err), "Merge database has incorrect user_version")

		side := side_database(t, &main, {{"one", pyramid(5.0, 6.0, true)}})
		merged, merge_err := offline_database_merge_database(&db, side)
		defer offline_regions_destroy(&merged)
		expect_ok(t, merge_err)
		testing.expect_value(t, len(merged), 1)
	}

	// Deleting a region writes the waiting hits, and evicts what the region
	// leaves to an ambient cache whose size was known.
	@(test)
	port__storage__offline_database__a_deleted_regions_copies_count_in_the_ambient_cache :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := temp_path("offline.db")
		defer temp_path_destroy(&path)
		db := offline_database_make(path.path)
		defer offline_database_destroy(&db)
		MAXIMUM :: 200 * 1024
		expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, MAXIMUM))
		region := region(t, &db, world())
		defer offline_region_destroy(&region)
		status: Offline_Region_Status
		held := resources("region")
		offline_database_put_region_resources(&db, region.id, held, &status)
		put(&db, style("https://example.com/ambient"), with_data(bytes_("ambient")))
		testing.expect(t, db.current_ambient_cache_size != nil)
		testing.expect(t, has(&db, held[0].resource))
		testing.expect_value(t, offline_database_pending_accessed_count(&db), 1)

		expect_ok(t, offline_database_delete_region(&db, &region))
		testing.expect_value(t, offline_database_pending_accessed_count(&db), 0)
		left := query(
			t,
			i64,
			path.path,
			"SELECT IFNULL(SUM(size), 0) FROM (SELECT LENGTH(data) AS size FROM tiles " +
			"UNION ALL SELECT LENGTH(data) FROM resources)",
		)
		testing.expectf(t, left <= MAXIMUM, "%d bytes left", left)
		tracked, ok := db.current_ambient_cache_size.?
		testing.expectf(t, ok && tracked <= MAXIMUM, "tracked: %d", tracked)
	}

	// A resize writes the waiting hits; one that evicts frees the pages too, and
	// knows the size of what is left.
	@(test)
	port__storage__offline_database__a_resize_flushes_evicts_and_packs :: proc(t: ^testing.T) {
		testkit.begin(t)
		path, db, stored := with_cached_resources(t)
		defer temp_path_destroy(&path)
		defer offline_database_destroy(&db)
		for resource in stored {
			testing.expect(t, has(&db, resource))
		}
		expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, 100 * 1024 * 1024))
		testing.expect_value(t, offline_database_pending_accessed_count(&db), 0)
		expect_accessed_after_100(t, path.path)

		for answered in resources("ambient") {
			put(&db, answered.resource, answered.response)
		}
		populated_size := file_size(t, path.path)
		MAXIMUM :: 200 * 1024
		expect_ok(t, offline_database_set_maximum_ambient_cache_size(&db, MAXIMUM))
		testing.expect(t, file_size(t, path.path) < populated_size / 2)
		tracked, ok := db.current_ambient_cache_size.?
		testing.expectf(t, ok && tracked <= MAXIMUM, "tracked: %d", tracked)
	}

	// A batch adds what it stored to the status, and nothing when it fails.
	@(test)
	port__storage__offline_database__a_batch_counts_what_it_stored :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := temp_path("offline.db")
		defer temp_path_destroy(&path)
		db := offline_database_make(path.path)
		defer offline_database_destroy(&db)
		region := region(t, &db, world())
		defer offline_region_destroy(&region)
		status := Offline_Region_Status {
			completed_resource_count = 1,
			completed_resource_size  = 10,
			completed_tile_count     = 1,
			completed_tile_size      = 10,
			required_resource_count  = 7,
		}
		batch := [?]Offline_Download_Buffer {
			{style("https://example.com/style"), with_data(bytes_("data"))},
			{tile("https://example.com/{z}/{x}/{y}", 0, 0, 0), with_data(bytes_("first"))},
			{tile("https://example.com/{z}/{x}/{y}", 0, 0, 1), with_data(bytes_("second"))},
		}
		offline_database_put_region_resources(&db, region.id, batch[:], &status)
		want := Offline_Region_Status {
			completed_resource_count = 4,
			completed_resource_size  = 25,
			completed_tile_count     = 3,
			completed_tile_size      = 21,
			required_resource_count  = 7,
		}
		testing.expect_value(t, status, want)

		sql(
			t,
			path.path,
			"CREATE TRIGGER fail_insert BEFORE INSERT ON tiles WHEN NEW.z = 3 " +
			"BEGIN SELECT RAISE(ABORT, 'injected failure'); END",
		)
		batch[0].resource = style("https://example.com/other")
		batch[1].resource = tile("https://example.com/{z}/{x}/{y}", 0, 0, 3)
		offline_database_put_region_resources(&db, region.id, batch[:], &status)
		testing.expect_value(t, status, want)
		testing.expect(t, !has(&db, style("https://example.com/other")))
	}

	// A row that can't be read is no copy, frees what was read of it, and stays,
	// as does one that breaks a constraint, whose error has SQLite's extended
	// code.
	@(test)
	port__storage__offline_database__an_unreadable_row_is_no_copy :: proc(t: ^testing.T) {
		testkit.begin(t)
		path, db, resources := with_cached_resources(t)
		defer temp_path_destroy(&path)
		defer offline_database_destroy(&db)
		Case :: struct {
			update: string,
			level:  support.Level,
			line:   string,
		}
		for c in ([]Case{{"UPDATE resources SET etag = x'00'", .Warn, OPERATION_FAILED + " code=1 action=read resource error=Invalid column type Blob at index: 0, name: etag"}, {"UPDATE resources SET etag = 'e', data = 7", .Warn, OPERATION_FAILED + " code=1 action=read resource error=Invalid type"}, {"UPDATE resources SET data = x'0102', compressed = 1", .Error, OPERATION_FAILED + " action=read resource error=deflate decompression error: incorrect header check"}}) {
			sql(t, path.path, c.update)
			logs := log_capture_make()
			defer log_capture_destroy(&logs)
			context.logger = logs.logger
			_, stored := stored_data(&db, resources[0])
			testing.expectf(t, !stored, "%s", c.update)
			testing.expectf(t, log_capture_count(&logs, c.level, LOG_TARGET_DATABASE, c.line) == 1, "%s", c.update)
		}
		testing.expect_value(t, query(t, i64, path.path, "SELECT COUNT(*) FROM resources"), 1)

		insert := "INSERT INTO resources (url, kind, accessed) VALUES (?1, 1, 1)"
		_, err := offline_database_execute(&db, insert, resources[0].url)
		unique, is_sqlite := err.(Database_Error_Sqlite)
		testing.expect(t, is_sqlite)
		testing.expect_value(t, unique.code, 2067)
		testing.expect_value(t, unique.message, "UNIQUE constraint failed: resources.url")
	}
}
