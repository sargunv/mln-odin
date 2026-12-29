#+test
#+private file
package mln_engine

// feature: sqlite-cache
@(require) import "core:slice"
// feature: sqlite-cache
@(require) import "core:strings"
// feature: sqlite-cache
@(require) import "core:sync"
// feature: sqlite-cache
@(require) import "core:testing"
// feature: sqlite-cache
@(require) import mln_style "mln:style"
// feature: sqlite-cache
@(require) import "mln:support"
// feature: sqlite-cache
@(require) import "mln:support/testkit"

when HAS_CACHE_DATABASE {
	@(test)
	storage__database_file_source__tests__loads_fail_immediately_after_the_worker_panics :: proc(t: ^testing.T) {
		testkit.begin(t)
		if testkit.in_child_run() {
			database := database_file_source_create(":memory:")
			database_file_source_invoke(database, support.task_from_proc(proc(_: ^Database_Worker) {
					panic("database task failed")
				}))
			pending, closed := support.channel_make(struct {})
			defer support.receiver_destroy(&closed)
			database_file_source_invoke(
				database,
				support.task_make(
					pending,
					proc(_: ^support.Sender(struct {}), _: ^Database_Worker) {},
					proc(pending: ^support.Sender(struct {})) {
						support.sender_destroy(pending)
					},
				),
			)
			_, received := support.receiver_recv(closed)
			testing.expect(t, !received)

			tx, rx := support.channel_make(Reason)
			defer support.receiver_destroy(&rx)
			resource := resource_style("https://example.com/style.json")
			defer resource_destroy(&resource)
			request := file_source_ext_request(
				(^File_Source)(&database.cache),
				&resource,
				support.closure_create(tx, proc(env: rawptr, response: Response) {
						response := response
						defer response_destroy(&response)
						error := response_error_ref(&response)
						assert(error != nil)
						support.sender_send((^support.Sender(Reason))(env)^, error.reason)
					}, support.sender_destroy),
			)
			defer request_destroy(&request)
			reason, answered, _ := support.receiver_try_recv(rx)
			testing.expect(t, answered)
			testing.expect_value(t, reason, Reason.Other)
			support.arc_release(database)
			return
		}
		// A panic ends the process, which says why.
		run, ok := testkit.child_run(t, {#procedure})
		if !ok {
			return
		}
		testing.expectf(t, !run.exited || run.exit_code != 0, "the child passed:\n%s", run.output)
		testing.expectf(t, strings.contains(run.output, "database task failed"), "the child printed:\n%s", run.output)
	}

	Shared_Flag :: struct {
		using arc: support.Arc,
		set:       bool, // atomic
	}

	@(test)
	storage__database_file_source__tests__a_drop_waits_for_the_work_sent_before :: proc(t: ^testing.T) {
		testkit.begin(t)
		database := database_file_source_create(":memory:")
		ran := support.arc_create(Shared_Flag{})
		defer support.arc_release(ran)
		flag := support.arc_clone(ran)
		database_file_source_invoke(database, support.task_make(flag, proc(flag: ^^Shared_Flag, _: ^Database_Worker) {
				sync.atomic_store_explicit(&flag^.set, true, .Seq_Cst)
			}, proc(flag: ^^Shared_Flag) {
				support.arc_release(flag^)
			}))
		support.arc_release(database)
		testing.expect(t, sync.atomic_load_explicit(&ran.set, .Seq_Cst))
	}

	// The last owner of a database may drop it on the database's thread.
	@(test)
	storage__database_file_source__tests__a_database_dropped_on_its_own_thread_ends :: proc(t: ^testing.T) {
		testkit.begin(t)
		// The database's thread may outlive the test, whose allocator it must
		// not use.
		context.allocator = support.process_allocator()
		database := database_file_source_create(":memory:")
		queue := queue_clone(&database.queue)
		defer queue_destroy(&queue)
		dropped, done := support.channel_make(struct {})
		defer support.receiver_destroy(&done)
		Captures :: struct {
			database: ^Database_File_Source, // Strong; nil once released.
			dropped:  support.Sender(struct {}), // Owned.
		}
		queue_post(
			&queue,
			support.task_make(Captures{database, dropped}, proc(captures: ^Captures, _: ^Database_Worker) {
					support.arc_release(captures.database)
					captures.database = nil
					support.sender_send(captures.dropped)
				}, proc(captures: ^Captures) {
					support.arc_release(captures.database)
					support.sender_destroy(&captures.dropped)
				}),
		)
		_, returned := support.receiver_recv(done)
		testing.expect(t, returned, "the drop returns")
	}

	// A stopped database drops the work sent to it, whose callback never runs,
	// and fails each load; stopping it again returns at once.
	@(test)
	port__storage__database_file_source__a_stopped_database_drops_the_work_sent_after :: proc(t: ^testing.T) {
		testkit.begin(t)
		Counts :: struct {
			ran:     int,
			dropped: int,
		}
		counts: Counts
		database := database_file_source_create(":memory:")
		defer support.arc_release(database)
		database_file_source_shut_down(database)
		database_file_source_shut_down(database)
		testing.expect(t, !database_file_source_is_on_database_thread(database))

		callback :: proc(counts: ^Counts) -> support.Task(Database_Result(struct {})) {
			return support.task_make(counts, proc(counts: ^^Counts, _: Database_Result(struct {})) {
				counts^.ran += 1
			}, proc(counts: ^^Counts) {
				counts^.dropped += 1
			})
		}
		database_file_source_maintain(database, .Clear, callback(&counts))
		testing.expect_value(t, counts, Counts{0, 1})
		database_file_source_set_maximum_ambient_cache_size(database, 0, callback(&counts))
		testing.expect_value(t, counts, Counts{0, 2})
		database_file_source_set_offline_region_observer(database, 1, nil, callback(&counts))
		testing.expect_value(t, counts, Counts{0, 3})
		database_file_source_set_offline_region_download_state(database, 1, .Active, callback(&counts))
		testing.expect_value(t, counts, Counts{0, 4})
		database_file_source_delete_offline_region(database, 1, callback(&counts))
		testing.expect_value(t, counts, Counts{0, 5})
		database_file_source_invalidate_offline_region(database, 1, callback(&counts))
		testing.expect_value(t, counts, Counts{0, 6})

		resource := resource_style("https://example.com/style.json")
		defer resource_destroy(&resource)
		res := answer((^File_Source)(&database.cache), &resource)
		defer response_destroy(&res)
		error := response_error_ref(&res)
		if testing.expect(t, error != nil) {
			testing.expect_value(t, error.reason, Reason.Other)
		}
	}

	// An update gives the region with the metadata it now has, which the
	// database keeps, and the callbacks run on the database's thread.
	@(test)
	port__storage__database_file_source__an_updated_region_has_its_new_metadata :: proc(t: ^testing.T) {
		testkit.begin(t)
		database := database_file_source_create(":memory:")
		defer support.arc_release(database)
		testing.expect(t, !database_file_source_is_on_database_thread(database))
		Given :: struct {
			database:  ^Database_File_Source,
			region:    Offline_Region,
			err:       bool,
			on_thread: bool,
		}
		given := Given {
			database = database,
		}
		defer offline_region_destroy(&given.region)
		callback :: proc(given: ^Given) -> support.Task(Database_Result(Offline_Region)) {
			offline_region_destroy(&given.region)
			return support.task_make(given, proc(given: ^^Given, result: Database_Result(Offline_Region)) {
				given^.region, given^.err = result.value, result.err != nil
				given^.on_thread = database_file_source_is_on_database_thread(given^.database)
			})
		}
		sw, _ := mln_style.lat_lng_make(1.0, 2.0)
		ne, _ := mln_style.lat_lng_make(3.0, 4.0)
		pyramid, err := offline_tile_pyramid_region_definition_make(
			"http://example.com/style",
			mln_style.lat_lng_bounds_hull(sw, ne),
			0.0,
			4.0,
			1.0,
			false,
		)
		testing.expect(t, err == nil)
		definition := Offline_Region_Definition(pyramid)
		defer offline_region_definition_destroy(&definition)
		database_file_source_create_offline_region(database, &definition, {1}, callback(&given))
		database_file_source_flush(database)
		testing.expect(t, !given.err && given.on_thread && slice.equal(given.region.metadata[:], []u8{1}))
		id := given.region.id

		metadata := make(Offline_Region_Metadata)
		append(&metadata, 2, 3)
		database_file_source_update_offline_region(database, id, metadata, nil, nil, callback(&given))
		database_file_source_flush(database)
		testing.expect(t, !given.err && given.region.id == id)
		testing.expect(t, slice.equal(given.region.metadata[:], []u8{2, 3}))
		database_file_source_update_offline_region(database, id, nil, nil, nil, callback(&given))
		database_file_source_flush(database)
		testing.expect(t, !given.err && slice.equal(given.region.metadata[:], []u8{2, 3}))
		database_file_source_update_offline_metadata(database, id, {4}, callback(&given))
		database_file_source_flush(database)
		testing.expect(t, !given.err && slice.equal(given.region.metadata[:], []u8{4}))
		database_file_source_update_offline_metadata(database, id + 1, {4}, callback(&given))
		database_file_source_flush(database)
		testing.expect(t, given.err && given.region.id == 0)
	}
}
