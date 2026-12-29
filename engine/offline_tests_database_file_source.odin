#+test
#+private file
package mln_engine

// feature: sqlite-cache
@(require) import "base:runtime"
// feature: sqlite-cache
@(require) import "core:slice"
// feature: sqlite-cache
@(require) import "core:strings"
// feature: sqlite-cache
@(require) import "core:testing"
// feature: sqlite-cache
@(require) import mln_style "mln:style"
// feature: sqlite-cache
@(require) import "mln:support"
// feature: sqlite-cache
@(require) import "mln:support/testkit"
// feature: sqlite-cache
@(require) import httpmock "mln:third_party/httpmock"
// feature: sqlite-cache
@(require) import mln_wire "mln:wire"

// The offline region API of the database file source: a region's
// lifecycle, from creation through downloads to deletion, and merging.

// A style without subresources. Outside the `when`, where it may shadow the
// package's `STYLE` (map_tests_ground.odin).
STYLE :: `{"version":8,"sources":{},"layers":[]}`

when HAS_CACHE_DATABASE {
	// The text lives in temp memory.
	error_text :: proc(err: Database_Error) -> string {
		b := strings.builder_make(context.temp_allocator)
		database_error_format(&b, err)
		return strings.to_string(b)
	}

	// An error ends the test with its text.
	unwrap :: proc(t: ^testing.T, err: Database_Error, loc := #caller_location) {
		if err != nil {
			testing.fail_now(t, error_text(err), loc)
		}
	}

	// Free the regions with `offline_regions_destroy`.
	list_offline_regions :: proc(source: ^Database_File_Source) -> (regions: Offline_Regions, err: Database_Error) {
		done, result := database_callback_make(Offline_Regions)
		database_file_source_list_offline_regions(source, done)
		return database_result_wait(result)
	}

	// The caller owns the region.
	get_offline_region :: proc(
		source: ^Database_File_Source,
		region_id: i64,
	) -> (
		region: Maybe(Offline_Region),
		err: Database_Error,
	) {
		done, result := database_callback_make(Maybe(Offline_Region))
		database_file_source_get_offline_region(source, region_id, done)
		return database_result_wait(result)
	}

	// Takes ownership of `definition`. The caller owns the region.
	create_offline_region :: proc(
		source: ^Database_File_Source,
		definition: Offline_Region_Definition,
		metadata: string,
	) -> (
		region: Offline_Region,
		err: Database_Error,
	) {
		definition := definition
		defer offline_region_definition_destroy(&definition)
		done, result := database_callback_make(Offline_Region)
		database_file_source_create_offline_region(source, &definition, transmute([]u8)metadata, done)
		return database_result_wait(result)
	}

	// The caller owns the region.
	update_offline_metadata :: proc(
		source: ^Database_File_Source,
		region_id: i64,
		metadata: string,
	) -> (
		region: Offline_Region,
		err: Database_Error,
	) {
		done, result := database_callback_make(Offline_Region)
		database_file_source_update_offline_metadata(source, region_id, transmute([]u8)metadata, done)
		return database_result_wait(result)
	}

	// Takes ownership of `observer`, a strong reference or nil.
	set_offline_region_observer :: proc(
		source: ^Database_File_Source,
		region_id: i64,
		observer: ^Offline_Region_Observer,
	) -> Database_Error {
		done, result := database_callback_make(struct {})
		database_file_source_set_offline_region_observer(source, region_id, observer, done)
		_, err := database_result_wait(result)
		return err
	}

	set_offline_region_download_state :: proc(
		source: ^Database_File_Source,
		region_id: i64,
		download_state: Offline_Region_Download_State,
	) -> Database_Error {
		done, result := database_callback_make(struct {})
		database_file_source_set_offline_region_download_state(source, region_id, download_state, done)
		_, err := database_result_wait(result)
		return err
	}

	// The caller owns the region.
	update_offline_region :: proc(
		source: ^Database_File_Source,
		region_id: i64,
	) -> (
		region: Offline_Region,
		err: Database_Error,
	) {
		done, result := database_callback_make(Offline_Region)
		database_file_source_update_offline_region(
			source,
			region_id,
			make(Offline_Region_Metadata),
			nil,
			.Active,
			done,
		)
		return database_result_wait(result)
	}

	get_offline_region_status :: proc(
		source: ^Database_File_Source,
		region_id: i64,
	) -> (
		status: Offline_Region_Status,
		err: Database_Error,
	) {
		done, result := database_callback_make(Offline_Region_Status)
		database_file_source_get_offline_region_status(source, region_id, done)
		return database_result_wait(result)
	}

	invalidate_offline_region :: proc(source: ^Database_File_Source, region_id: i64) -> Database_Error {
		done, result := database_callback_make(struct {})
		database_file_source_invalidate_offline_region(source, region_id, done)
		_, err := database_result_wait(result)
		return err
	}

	delete_offline_region :: proc(source: ^Database_File_Source, region_id: i64) -> Database_Error {
		done, result := database_callback_make(struct {})
		database_file_source_delete_offline_region(source, region_id, done)
		_, err := database_result_wait(result)
		return err
	}

	maintain :: proc(source: ^Database_File_Source, maintenance: Cache_Database_Operation) -> Database_Error {
		done, result := database_callback_make(struct {})
		database_file_source_maintain(source, maintenance, done)
		_, err := database_result_wait(result)
		return err
	}

	// Free the regions with `offline_regions_destroy`.
	merge_offline_regions :: proc(
		source: ^Database_File_Source,
		path: string,
	) -> (
		regions: Offline_Regions,
		err: Database_Error,
	) {
		done, result := database_callback_make(Offline_Regions)
		database_file_source_merge_offline_regions(source, path, done)
		return database_result_wait(result)
	}

	expect_regions :: proc(
		t: ^testing.T,
		source: ^Database_File_Source,
		want: []Offline_Region,
		loc := #caller_location,
	) {
		regions, err := list_offline_regions(source)
		defer offline_regions_destroy(&regions)
		unwrap(t, err, loc)
		if testing.expect_value(t, len(regions), len(want), loc) {
			for &region, i in regions {
				testing.expectf(t, offline_region_equal(&region, &want[i]), "region %d", i, loc = loc)
			}
		}
	}

	expect_region :: proc(
		t: ^testing.T,
		source: ^Database_File_Source,
		want: ^Offline_Region,
		loc := #caller_location,
	) {
		found, err := get_offline_region(source, want.id)
		unwrap(t, err, loc)
		region, ok := &found.?
		if testing.expect(t, ok, "no region", loc = loc) {
			testing.expect(t, offline_region_equal(region, want), loc = loc)
			offline_region_destroy(region)
		}
	}

	// A database file source with its database at `path`: a strong reference.
	database_file_source :: proc(path: ^Temp_Path) -> ^Database_File_Source {
		online := online_file_source_create(support.arc_create(network_status_make(), network_status_destroy))
		return database_file_source_with_offline(path.path, &online.file_source, registry())
	}

	// Free it with `offline_region_definition_destroy`.
	definition :: proc(t: ^testing.T, style_url: string, loc := #caller_location) -> Offline_Region_Definition {
		south_west, south_west_err := mln_style.lat_lng_make(1.0, 2.0)
		north_east, north_east_err := mln_style.lat_lng_make(3.0, 4.0)
		testing.expect(t, south_west_err == nil && north_east_err == nil, loc = loc)
		bounds := mln_style.lat_lng_bounds_hull(south_west, north_east)
		pyramid, err := offline_tile_pyramid_region_definition_make(style_url, bounds, 0.0, 0.0, 1.0, false)
		testing.expect(t, err == nil, loc = loc)
		return pyramid
	}

	// Free it with `httpmock.mock_server_destroy`.
	server_start :: proc(t: ^testing.T, loc := #caller_location) -> ^httpmock.Mock_Server {
		server, err := httpmock.mock_server_start()
		if !testing.expect_value(t, err, nil, loc) {
			testing.fail_now(t, "no server", loc)
		}
		return server
	}

	// A server with a style that has no subresources. Free it with
	// `httpmock.mock_server_destroy`.
	style_server :: proc(t: ^testing.T, loc := #caller_location) -> ^httpmock.Mock_Server {
		server := server_start(t, loc)
		httpmock.mock_server_mock(server, {method = "GET", path = "/style.json"}, {status = 200, body = STYLE})
		return server
	}

	// Sends every status the region reports.
	Status_Observer :: struct {
		using arc:               support.Arc,
		offline_region_observer: Offline_Region_Observer,
		statuses:                support.Sender(Offline_Region_Status), // Owned.
	}

	@(rodata)
	status_observer_vtable := Offline_Region_Observer_VTable {
		status_changed = status_observer_status_changed,
	}

	// A strong reference. Takes ownership of `tx`.
	status_observer_create :: proc(tx: support.Sender(Offline_Region_Status)) -> ^Offline_Region_Observer {
		self := support.arc_create(Status_Observer{statuses = tx}, status_observer_destroy)
		self.offline_region_observer = {
			owner  = &self.arc,
			vtable = &status_observer_vtable,
		}
		return &self.offline_region_observer
	}

	// For the last `arc_release`.
	status_observer_destroy :: proc(self: ^Status_Observer) {
		support.sender_destroy(&self.statuses)
	}

	status_observer_status_changed :: proc(observer: ^Offline_Region_Observer, status: Offline_Region_Status) {
		self := container_of(observer, Status_Observer, "offline_region_observer")
		_ = support.sender_send(self.statuses, status)
	}

	// Free the statuses with `support.receiver_destroy`.
	observe :: proc(
		t: ^testing.T,
		source: ^Database_File_Source,
		region: ^Offline_Region,
		loc := #caller_location,
	) -> support.Receiver(Offline_Region_Status) {
		tx, rx := support.channel_make(Offline_Region_Status)
		unwrap(t, set_offline_region_observer(source, region.id, status_observer_create(tx)), loc)
		return rx
	}

	// Waits for the download to finish.
	wait_until_complete :: proc(
		t: ^testing.T,
		statuses: support.Receiver(Offline_Region_Status),
		loc := #caller_location,
	) -> Offline_Region_Status {
		for {
			status, received := support.receiver_recv(statuses)
			if !received {
				testing.fail_now(t, "status", loc)
			}
			if offline_region_status_complete(&status) && status.download_state == .Inactive {
				return status
			}
		}
	}

	// Whether `err` is `Database_Error_Region_Not_Found(id)`.
	not_found :: proc(err: Database_Error, id: i64) -> bool {
		region_id, is_not_found := err.(Database_Error_Region_Not_Found)
		return is_not_found && i64(region_id) == id
	}

	@(test)
	offline__tests__database_file_source__a_region_lives_from_creation_to_deletion :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
			return
		}
		path := temp_path("cache.db")
		defer temp_path_destroy(&path)
		source := database_file_source(&path)
		defer support.arc_release(source)
		server := style_server(t)
		defer httpmock.mock_server_destroy(server)
		style_url := httpmock.mock_server_url(server, "/style.json")
		defer delete(style_url)

		region, region_err := create_offline_region(source, definition(t, style_url), "one")
		unwrap(t, region_err)
		defer offline_region_destroy(&region)
		testing.expect_value(t, string(region.metadata[:]), "one")
		expect_regions(t, source, slice.from_ptr(&region, 1))
		expect_region(t, source, &region)
		other, other_err := get_offline_region(source, region.id + 1)
		unwrap(t, other_err)
		testing.expect(t, other == nil)

		updated, updated_err := update_offline_metadata(source, region.id, "two")
		unwrap(t, updated_err)
		defer offline_region_destroy(&updated)
		testing.expect_value(t, string(updated.metadata[:]), "two")
		testing.expect_value(t, updated.id, region.id)
		expect_region(t, source, &updated)

		status, status_err := get_offline_region_status(source, region.id)
		unwrap(t, status_err)
		testing.expect_value(t, status.download_state, Offline_Region_Download_State.Inactive)
		testing.expect_value(t, status.completed_resource_count, 0)

		statuses := observe(t, source, &region)
		defer support.receiver_destroy(&statuses)
		unwrap(t, set_offline_region_download_state(source, region.id, .Active))
		status = wait_until_complete(t, statuses)
		testing.expect_value(t, status.completed_resource_count, 1)
		status, status_err = get_offline_region_status(source, region.id)
		unwrap(t, status_err)
		testing.expect_value(t, status.completed_resource_count, 1)
		testing.expect(t, offline_region_status_complete(&status))

		unwrap(t, invalidate_offline_region(source, region.id))
		unwrap(t, delete_offline_region(source, region.id))
		expect_regions(t, source, {})
		id := region.id
		_, status_err = get_offline_region_status(source, id)
		testing.expect(t, not_found(status_err, id))
		testing.expect(t, not_found(set_offline_region_download_state(source, id, .Active), id))
		testing.expect(t, not_found(set_offline_region_observer(source, id, nil), id))
		testing.expect(t, not_found(invalidate_offline_region(source, id), id))
		testing.expect(t, not_found(delete_offline_region(source, id), id))
		no_metadata, no_metadata_err := update_offline_metadata(source, id, "")
		defer offline_region_destroy(&no_metadata)
		testing.expect(t, not_found(no_metadata_err, id))
		no_update, no_update_err := update_offline_region(source, id)
		defer offline_region_destroy(&no_update)
		testing.expect(t, not_found(no_update_err, id))
	}

	@(test)
	offline__tests__database_file_source__a_deleted_region_stops_downloading :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := temp_path("cache.db")
		defer temp_path_destroy(&path)
		network := stub_file_source_create(.Manual)
		defer support.arc_release(network)
		source := database_file_source_with_offline(path.path, &support.arc_clone(network).file_source, registry())
		defer support.arc_release(source)
		region, region_err := create_offline_region(source, definition(t, "http://example.com/style.json"), "")
		unwrap(t, region_err)
		defer offline_region_destroy(&region)
		statuses := observe(t, source, &region)
		defer support.receiver_destroy(&statuses)
		unwrap(t, set_offline_region_download_state(source, region.id, .Active))
		resource, style := stub_file_source_wait_for_held(network)
		defer resource_destroy(&resource)
		defer responder_destroy(&style)
		unwrap(t, delete_offline_region(source, region.id))
		for {
			status, received, _ := support.receiver_try_recv(statuses)
			if !received {
				break
			}
			testing.expect(t, !offline_region_status_complete(&status))
		}

		// The style answers after the deletion; the download it belonged to is
		// gone, so the observer hears nothing more, once what the answer sent
		// to the database's thread has run.
		response := response_ok(mln_wire.shared_bytes_create(slice.clone_to_dynamic(transmute([]u8)string(STYLE))))
		responder_send(&style, response)
		regions, regions_err := list_offline_regions(source)
		defer offline_regions_destroy(&regions)
		unwrap(t, regions_err)
		_, heard, _ := support.receiver_try_recv(statuses)
		testing.expect(t, !heard)
		left, left_responder, is_left := stub_file_source_take_first(network, proc(_: ^Resource) -> bool {return true})
		defer resource_destroy(&left)
		defer responder_destroy(&left_responder)
		testing.expect(t, !is_left)
	}

	@(test)
	offline__tests__database_file_source__resetting_the_database_stops_downloads_before_region_ids_are_reused :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		path := temp_path("cache.db")
		defer temp_path_destroy(&path)
		network := stub_file_source_create(.Manual)
		defer support.arc_release(network)
		source := database_file_source_with_offline(path.path, &support.arc_clone(network).file_source, registry())
		defer support.arc_release(source)
		create :: proc(
			t: ^testing.T,
			source: ^Database_File_Source,
			url: string,
			loc := #caller_location,
		) -> Offline_Region {
			region, err := create_offline_region(source, definition(t, url, loc), "")
			unwrap(t, err, loc)
			return region
		}
		start :: proc(
			t: ^testing.T,
			source: ^Database_File_Source,
			network: ^Stub_File_Source,
			id: i64,
			loc := #caller_location,
		) -> (
			Resource,
			Responder,
		) {
			unwrap(t, set_offline_region_download_state(source, id, .Active), loc)
			return stub_file_source_wait_for_held(network)
		}

		old := create(t, source, "https://example.com/old")
		defer offline_region_destroy(&old)
		old_resource, request := start(t, source, network, old.id)
		defer resource_destroy(&old_resource)
		defer responder_destroy(&request)
		unwrap(t, maintain(source, .Reset))
		testing.expect(t, responder_is_cancelled(&request))

		new_ := create(t, source, "https://example.com/new")
		defer offline_region_destroy(&new_)
		testing.expect_value(t, new_.id, old.id)
		status, status_err := get_offline_region_status(source, new_.id)
		unwrap(t, status_err)
		testing.expect_value(t, status.download_state, Offline_Region_Download_State.Inactive)
		new_resource, new_request := start(t, source, network, new_.id)
		defer resource_destroy(&new_resource)
		defer responder_destroy(&new_request)
		testing.expect_value(t, new_resource.url, "https://example.com/new")
	}

	// A download after invalidating the region revalidates the style with the
	// server, and a 304 keeps it.
	@(test)
	offline__tests__database_file_source__a_download_refreshes_an_invalidated_region :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
			return
		}
		path := temp_path("cache.db")
		defer temp_path_destroy(&path)
		source := database_file_source(&path)
		defer support.arc_release(source)
		server := server_start(t)
		defer httpmock.mock_server_destroy(server)
		revalidated := httpmock.mock_server_mock(
			server,
			{method = "GET", path = "/style.json", headers = {{"If-None-Match", `"style-1"`}}},
			{status = 304, headers = {{"Cache-Control", "max-age=3600"}}},
		)
		fetched := httpmock.mock_server_mock(
			server,
			{method = "GET", path = "/style.json"},
			{status = 200, headers = {{"ETag", `"style-1"`}}, body = STYLE},
		)

		style_url := httpmock.mock_server_url(server, "/style.json")
		defer delete(style_url)
		region, region_err := create_offline_region(source, definition(t, style_url), "")
		unwrap(t, region_err)
		defer offline_region_destroy(&region)
		statuses := observe(t, source, &region)
		defer support.receiver_destroy(&statuses)
		unwrap(t, set_offline_region_download_state(source, region.id, .Active))
		downloaded := wait_until_complete(t, statuses)
		testing.expect_value(t, [2]int{httpmock.mock_calls(fetched), httpmock.mock_calls(revalidated)}, [2]int{1, 0})

		unwrap(t, invalidate_offline_region(source, region.id))
		unwrap(t, set_offline_region_download_state(source, region.id, .Active))
		refreshed := wait_until_complete(t, statuses)
		testing.expect_value(t, [2]int{httpmock.mock_calls(fetched), httpmock.mock_calls(revalidated)}, [2]int{1, 1})
		testing.expect_value(t, refreshed.completed_resource_count, downloaded.completed_resource_count)
		testing.expect_value(t, refreshed.completed_resource_size, downloaded.completed_resource_size)
	}

	@(test)
	offline__tests__database_file_source__merging_copies_the_regions_of_another_database :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := temp_path("cache.db")
		defer temp_path_destroy(&path)
		side_path := temp_path_sibling(&path, "side.db", context.allocator)
		defer delete(side_path)
		side_region: Offline_Region
		defer offline_region_destroy(&side_region)
		{
			side := offline_database_make(side_path)
			defer offline_database_destroy(&side)
			side_definition := definition(t, "http://example.com/style.json")
			defer offline_region_definition_destroy(&side_definition)
			side_err: Database_Error
			side_region, side_err = offline_database_create_region(
				&side,
				&side_definition,
				transmute([]u8)string("side"),
			)
			unwrap(t, side_err)
		}
		source := database_file_source(&path)
		defer support.arc_release(source)

		merged, merged_err := merge_offline_regions(source, side_path)
		defer offline_regions_destroy(&merged)
		unwrap(t, merged_err)
		if testing.expect_value(t, len(merged), 1) {
			testing.expect(t, offline_region_definition_equal(&merged[0].definition, &side_region.definition))
			testing.expect_value(t, string(merged[0].metadata[:]), "side")
		}
		expect_regions(t, source, merged[:])

		missing_path := temp_path_sibling(&path, "missing.db", context.allocator)
		defer delete(missing_path)
		missing, missing_err := merge_offline_regions(source, missing_path)
		defer offline_regions_destroy(&missing)
		message, is_failed := missing_err.(Database_Error_Failed)
		testing.expectf(
			t,
			is_failed && strings.contains(string(message), "user_version"),
			"%d regions, %s",
			len(missing),
			error_text(missing_err),
		)
	}
}
