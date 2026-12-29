#+test
#+private file
package mln_engine

// feature: sqlite-cache
@(require) import "core:fmt"
// feature: sqlite-cache
@(require) import "core:slice"
// feature: sqlite-cache
@(require) import "core:strings"
// feature: sqlite-cache
@(require) import "core:testing"
// feature: sqlite-cache
@(require) import "mln:support"
// feature: sqlite-cache
@(require) import "mln:support/testkit"
// feature: sqlite-cache
@(require) import rusqlite "mln:third_party/rusqlite"
// feature: sqlite-cache
@(require) import mln_wire "mln:wire"

// The resources and the responses that the helpers make live in temp memory,
// the databases and their answers are from `context.allocator`, so that a test
// sees their leaks.

when HAS_CACHE_DATABASE {
	// In temp memory.
	cache_only :: proc(url: string) -> Resource {
		return resource_with_tile_data(.Unknown, url, nil, .Cache_Only, context.temp_allocator)
	}

	// The text of `cached`'s data.
	CACHED :: "cached"

	// In temp memory.
	cached :: proc() -> Response {
		bytes_ := slice.clone_to_dynamic(transmute([]u8)string(CACHED), context.temp_allocator)
		return response_ok(mln_wire.shared_bytes_create(bytes_, context.temp_allocator), context.temp_allocator)
	}

	is_not_found :: proc(res: ^Response) -> bool {
		error := response_error_ref(res)
		return error != nil && error.reason == .Not_Found
	}

	// Puts `cached` into `source`.
	put_cached :: proc(source: ^Database_File_Source, resource: ^Resource) {
		response := cached()
		cache_put(&source.cache, resource, &response)
	}

	// The caller owns the answer.
	get :: proc(source: ^Database_File_Source, resource: ^Resource) -> Response {
		return answer((^File_Source)(&source.cache), resource)
	}

	// Checks that `source` answers with the data of `cached`.
	expect_cached :: proc(t: ^testing.T, source: ^Database_File_Source, resource: ^Resource, loc := #caller_location) {
		res := get(source, resource)
		defer response_destroy(&res)
		data := response_data(&res)
		if testing.expectf(t, data != nil, "%v", res, loc = loc) {
			testing.expect_value(t, string(data.bytes[:]), CACHED, loc)
		}
	}

	expect_not_found :: proc(
		t: ^testing.T,
		source: ^Database_File_Source,
		resource: ^Resource,
		loc := #caller_location,
	) {
		res := get(source, resource)
		defer response_destroy(&res)
		testing.expectf(t, is_not_found(&res), "%v", res, loc = loc)
	}

	@(test)
	storage__tests__database_file_source__it_loads_what_may_come_from_the_cache_but_files_and_assets :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		database := database_file_source_create(":memory:")
		defer support.arc_release(database)
		source := (^File_Source)(&database.cache)
		http := cache_only("http://example.com")
		asset := cache_only("asset://example.json")
		file := cache_only("file://example.json")
		testing.expect(t, file_source_can_request(source, &http))
		testing.expect(t, !file_source_can_request(source, &asset))
		testing.expect(t, !file_source_can_request(source, &file))
		network_only := resource_with_tile_data(
			.Unknown,
			"http://example.com",
			nil,
			.Network_Only,
			context.temp_allocator,
		)
		testing.expect(t, !file_source_can_request(source, &network_only))
	}

	@(test)
	storage__tests__database_file_source__a_volatile_resource_is_neither_stored_nor_read_from_the_cache :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		source := database_file_source_create(":memory:")
		defer support.arc_release(source)
		volatile := cache_only("http://example.invalid/volatile")
		volatile.storage_policy = .Volatile
		put_cached(source, &volatile)
		permanent := cache_only("http://example.invalid/volatile")
		expect_not_found(t, source, &permanent)

		stored := cache_only("http://example.invalid/stored")
		put_cached(source, &stored)
		expect_cached(t, source, &stored)
		stored.storage_policy = .Volatile
		expect_not_found(t, source, &stored)
	}

	// A failed write of cache hits' `accessed` times isn't retried while the
	// database is idle; the next cache hit retries it.
	@(test)
	storage__tests__database_file_source__a_failed_accessed_flush_waits_for_the_next_read :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := temp_path("maintenance.db")
		defer temp_path_destroy(&path)
		resource := cache_only("https://example.com/maintenance")
		{
			db := offline_database_make(path.path)
			defer offline_database_destroy(&db)
			response := cached()
			_, _ = offline_database_put(&db, &resource, &response)
		}

		marker := fmt.aprintf("accessed failure %s", path.path)
		defer delete(marker)
		sql, sql_err := rusqlite.connection_open(path.path)
		defer rusqlite.connection_destroy(&sql)
		testing.expect_value(t, sql_err, nil)
		testing.expect_value(t, rusqlite.connection_execute_batch(&sql, "UPDATE resources SET accessed = 0"), nil)
		testing.expect_value(
			t,
			rusqlite.connection_execute_batch(
				&sql,
				fmt.tprintf(
					"CREATE TRIGGER fail_accessed BEFORE UPDATE OF accessed ON resources " +
					"BEGIN SELECT RAISE(ABORT, '%s'); END",
					marker,
				),
			),
			nil,
		)
		failed, failures := support.channel_make(struct {})
		defer support.receiver_destroy(&failures)
		Watched :: struct {
			failed: support.Sender(struct {}), // Owned.
			marker: string, // Borrowed: valid until the watch is removed.
		}
		unwatch := watch(support.closure_create(Watched{failed, marker}, proc(env: rawptr, fields: string) {
				watched := (^Watched)(env)
				if strings.contains(fields, "flush accessed timestamps") && strings.contains(fields, watched.marker) {
					support.sender_send(watched.failed)
				}
			}, proc(env: ^Watched) {
				support.sender_destroy(&env.failed)
			}))
		defer unwatch_destroy(&unwatch)

		source := database_file_source_create(path.path)
		defer support.arc_release(source)
		expect_cached(t, source, &resource)
		_, reported := support.receiver_recv(failures)
		testing.expect(t, reported)
		// Once the flush's task has ended, no retry waits for its time.
		paused := database_file_source_pause(source)
		paused_destroy(&paused)
		_, retried, _ := support.receiver_try_recv(failures)
		testing.expect(t, !retried, "failed flush retried while idle")
		testing.expect(t, !database_file_source_has_timed_task(source), "failed flush waits to retry while idle")

		expect_cached(t, source, &resource)
		_, reported = support.receiver_recv(failures)
		testing.expect(t, reported)
	}

	// Runs a maintenance operation and waits for its callback on the database
	// thread. The error, nil for success, lives in temp memory.
	run_operation :: proc(source: ^Database_File_Source, operation: Cache_Database_Operation) -> Database_Error {
		done, result := database_callback_make(struct {})
		database_file_source_maintain(source, operation, done)
		_, err := database_result_wait(result)
		return err
	}

	// The cache maintenance operations reach the database and report its
	// errors.
	@(test)
	storage__tests__database_file_source__cache_maintenance_reaches_the_database :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := temp_path("cache-maintenance.db")
		defer temp_path_destroy(&path)
		source := database_file_source_create(path.path)
		defer support.arc_release(source)
		resource := cache_only("https://example.com/maintained")

		put_cached(source, &resource)
		expect_cached(t, source, &resource)
		testing.expect_value(t, run_operation(source, .Invalidate), nil)
		// Stale, but still usable.
		invalidated := get(source, &resource)
		defer response_destroy(&invalidated)
		testing.expect(
			t,
			!caching_is_fresh(&invalidated.caching, now()) && caching_is_usable(&invalidated.caching, now()),
		)

		put_cached(source, &resource)
		testing.expect_value(t, run_operation(source, .Clear), nil)
		expect_not_found(t, source, &resource)

		put_cached(source, &resource)
		testing.expect_value(t, run_operation(source, .Reset), nil)
		expect_not_found(t, source, &resource)

		testing.expect_value(t, run_operation(source, .Pack), nil)

		done, resized := database_callback_make(struct {})
		database_file_source_set_maximum_ambient_cache_size(source, 0, done)
		_, resize_err := database_result_wait(resized)
		testing.expect_value(t, resize_err, nil)
		put_cached(source, &resource)
		expect_not_found(t, source, &resource)

		read_only := database_file_source_read_only(path.path)
		defer support.arc_release(read_only)
		error := run_operation(read_only, .Clear)
		testing.expect(t, error != nil)
		text := strings.builder_make(context.temp_allocator)
		database_error_format(&text, error)
		testing.expect_value(t, strings.to_string(text), "Cannot modify database in read-only mode")
	}
}
