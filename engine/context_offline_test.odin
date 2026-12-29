#+test
#+private file
package mln_engine

// feature: sqlite-cache
@(require) import "core:strings"
@(require) import "core:testing"
@(require) import mln_style "mln:style"
@(require) import "mln:support"
@(require) import "mln:support/testkit"

// `registry` under a name that context_test.odin can call: its own `registry`
// hides the package's there.
@(private = "package")
tests_registry :: proc() -> ^Registry {
	return registry()
}

when HAS_CACHE_DATABASE {
	Observer :: struct {
		using arc:               support.Arc,
		offline_region_observer: Offline_Region_Observer,
		states:                  support.Sender(Offline_Region_Download_State), // Owned.
	}

	@(rodata)
	observer_vtable := Offline_Region_Observer_VTable {
		status_changed = observer_status_changed,
	}

	// Takes ownership of `tx`.
	observer_create :: proc(tx: support.Sender(Offline_Region_Download_State)) -> ^Offline_Region_Observer {
		self := support.arc_create(Observer{states = tx}, observer_destroy)
		self.offline_region_observer = {
			owner  = &self.arc,
			vtable = &observer_vtable,
		}
		return &self.offline_region_observer
	}

	observer_destroy :: proc(self: ^Observer) {
		support.sender_destroy(&self.states)
	}

	observer_status_changed :: proc(observer: ^Offline_Region_Observer, status: Offline_Region_Status) {
		self := container_of(observer, Observer, "offline_region_observer")
		support.sender_send(self.states, status.download_state)
	}

	create_region :: proc(offline: ^Offline) -> (region: Offline_Region, err: mln_style.Error) {
		pyramid := offline_tile_pyramid_region_definition_make(
			"https://example.com/style.json",
			mln_style.LAT_LNG_BOUNDS_WORLD,
			0.0,
			0.0,
			1.0,
			false,
		) or_return
		definition := Offline_Region_Definition(pyramid)
		defer offline_region_definition_destroy(&definition)
		return offline_create_region(offline, &definition, nil)
	}

	// Frees the regions of `offline_regions`, and their array.
	regions_destroy :: proc(regions: ^[dynamic]Offline_Region) {
		support.destroy_all(regions[:], offline_region_destroy)
		delete(regions^)
		regions^ = nil
	}

	new_metadata :: proc() -> Offline_Region_Metadata {
		metadata := make([dynamic]u8)
		append(&metadata, "new")
		return Offline_Region_Metadata(metadata)
	}

	expect_kind :: proc(t: ^testing.T, err: mln_style.Error, kind: mln_style.Error_Kind, loc := #caller_location) {
		if testing.expect(t, err != nil, loc = loc) {
			testing.expect_value(t, err.kind, kind, loc)
		}
	}

	// Checks that the database has `region` and no other.
	expect_only_region :: proc(t: ^testing.T, offline: ^Offline, region: ^Offline_Region, loc := #caller_location) {
		regions, err := offline_regions(offline)
		defer regions_destroy(&regions)
		testing.expect(t, err == nil, loc = loc)
		if testing.expect_value(t, len(regions), 1, loc) {
			testing.expect(t, offline_region_equal(&regions[0], region), loc = loc)
		}
	}

	@(test)
	context__offline__tests__a_database_worker_panic_cancels_waiting_and_later_region_queries :: proc(t: ^testing.T) {
		testkit.begin(t)
		if testkit.in_child_run() {
			database := database_file_source_with_offline(":memory:", nil, registry())
			defer support.arc_release(database)
			paused := database_file_source_pause(database)
			database_file_source_invoke(database, support.task_from_proc(proc(_: ^Database_Worker) {
					panic("database task failed")
				}))
			call, call_err := db_call_make(Offline_Regions, database)
			testing.expect(t, call_err == nil)
			database_file_source_list_offline_regions(database, call.reply)
			paused_destroy(&paused)
			waiting, waiting_err := db_call_wait(call)
			defer regions_destroy(&waiting)
			expect_kind(t, waiting_err, .Cancelled)
			offline := Offline {
				database = database,
			}
			regions, err := offline_regions(&offline)
			defer regions_destroy(&regions)
			expect_kind(t, err, .Cancelled)
			return
		}
		// dropped: unwinding (partial): the waiting query and a later one fail
		// with `.Cancelled`.
		run, ok := testkit.child_run(t, {#procedure})
		if !ok {
			return
		}
		testing.expectf(t, !run.exited || run.exit_code != 0, "the child passed:\n%s", run.output)
		testing.expectf(t, strings.contains(run.output, "database task failed"), "the child printed:\n%s", run.output)
	}

	@(test)
	context__offline__tests__updating_a_region_installs_the_observer_before_starting_the_download :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		network := stub_file_source_create(.Manual)
		database := database_file_source_with_offline(":memory:", &network.file_source, registry())
		defer support.arc_release(database)
		offline := Offline {
			database = database,
		}
		region, region_err := create_region(&offline)
		defer offline_region_destroy(&region)
		testing.expect(t, region_err == nil)
		tx, rx := support.channel_make(Offline_Region_Download_State)
		defer support.receiver_destroy(&rx)
		updated, updated_err := offline_update_region(
			&offline,
			region.id,
			new_metadata(),
			observer_create(tx),
			.Active,
		)
		defer offline_region_destroy(&updated)
		testing.expect(t, updated_err == nil)
		testing.expect_value(t, string(updated.metadata[:]), "new")
		state, received, _ := support.receiver_try_recv(rx)
		testing.expect(t, received)
		testing.expect_value(t, state, Offline_Region_Download_State.Active)

		expect_only_region(t, &offline, &updated)
		status, status_err := offline_region_status(&offline, region.id)
		testing.expect(t, status_err == nil)
		testing.expect_value(t, status.download_state, Offline_Region_Download_State.Active)
	}

	@(test)
	context__offline__tests__a_failed_download_update_leaves_region_metadata_unchanged :: proc(t: ^testing.T) {
		testkit.begin(t)
		// With no network source the database can save metadata but can't start a download.
		database := database_file_source_with_offline(":memory:", nil, registry())
		defer support.arc_release(database)
		offline := Offline {
			database = database,
		}
		region, region_err := create_region(&offline)
		defer offline_region_destroy(&region)
		testing.expect(t, region_err == nil)
		update_err :: proc(offline: ^Offline, id: i64) -> mln_style.Error {
			region, err := offline_update_region(offline, id, new_metadata(), nil, .Active)
			offline_region_destroy(&region)
			return err
		}
		expect_kind(t, update_err(&offline, region.id), .Failed)
		expect_kind(t, update_err(&offline, region.id + 1), .Not_Found)
		expect_only_region(t, &offline, &region)
	}

	// An observer that is set hears of the download, and one that is replaced
	// by none drops.
	@(test)
	port__context__offline__an_observer_is_set_and_removed :: proc(t: ^testing.T) {
		testkit.begin(t)
		network := stub_file_source_create(.Manual)
		database := database_file_source_with_offline(":memory:", &network.file_source, registry())
		defer support.arc_release(database)
		offline := Offline {
			database = database,
		}
		region, region_err := create_region(&offline)
		defer offline_region_destroy(&region)
		testing.expect(t, region_err == nil)
		tx, rx := support.channel_make(Offline_Region_Download_State)
		defer support.receiver_destroy(&rx)
		testing.expect(t, offline_set_region_observer(&offline, region.id, observer_create(tx)) == nil)
		testing.expect(t, offline_set_region_download_state(&offline, region.id, .Active) == nil)
		state, received := support.receiver_recv(rx)
		testing.expect(t, received)
		testing.expect_value(t, state, Offline_Region_Download_State.Active)
		testing.expect(t, offline_set_region_observer(&offline, region.id, nil) == nil)
		for {
			_ = support.receiver_recv(rx) or_break
		}
	}

	// Every operation refuses to wait on the database's own thread, and still
	// takes what it is given: nothing here is made with a registry or a network.
	@(test)
	port__context__offline__an_operation_on_the_database_thread_fails_and_drops_its_arguments :: proc(t: ^testing.T) {
		testkit.begin(t)
		database := database_file_source_create(":memory:")
		defer support.arc_release(database)
		tx, rx := support.channel_make(Offline_Region_Download_State)
		defer support.receiver_destroy(&rx)
		Captures :: struct {
			t:        ^testing.T,
			database: ^Database_File_Source,
			tx:       support.Sender(Offline_Region_Download_State), // Owned.
		}
		database_file_source_invoke(
			database,
			support.task_make(Captures{t, database, tx}, proc(captures: ^Captures, _: ^Database_Worker) {
					offline := Offline {
						database = captures.database,
					}
					_, err := offline_update_region(
						&offline,
						1,
						new_metadata(),
						observer_create(support.sender_clone(captures.tx)),
						.Active,
					)
					expect_kind(captures.t, err, .Invalid_State)
					err = offline_set_region_observer(&offline, 1, observer_create(support.sender_clone(captures.tx)))
					expect_kind(captures.t, err, .Invalid_State)
				}, proc(captures: ^Captures) {
					support.sender_destroy(&captures.tx)
				}),
		)
		// Fails once the observers and the task are gone.
		_, received := support.receiver_recv(rx)
		testing.expect(t, !received)
	}

	@(test)
	port__context__offline__merging_reports_a_path_that_names_no_file :: proc(t: ^testing.T) {
		testkit.begin(t)
		dir := testkit.temp_dir(t)
		for path in ([6]string{"", ":memory:", "file:side.db", "side\x00.db", dir, "/nonexistent_dir_mln_ctx_test/side.db"}) {
			expect_kind(t, offline_check_side_database(path), .Invalid_Argument)
		}
	}
}
