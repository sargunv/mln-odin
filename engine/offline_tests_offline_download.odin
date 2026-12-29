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
@(require) import "core:testing"
// feature: sqlite-cache
@(require) import mln_style "mln:style"
// feature: sqlite-cache
@(require) import "mln:support"
// feature: sqlite-cache
@(require) import "mln:support/testkit"
// feature: sqlite-cache
@(require) import geo_types "mln:third_party/geo_types"
// feature: sqlite-cache
@(require) import mln_wire "mln:wire"

// The offline downloads: what a download fetches and counts, how it reports
// progress and errors, and how it refreshes an invalidated region. The
// database and the downloads run on the test's thread, as on a database's
// worker, over a stub network.
//
// What a test keeps past a turn of its loop is from `context.allocator`, not
// temp memory, which a queue may free after a task.

when HAS_CACHE_DATABASE {
	// A value that a test shares with its closures. Everything runs on the
	// test's thread.
	Shared_Cell :: struct($T: typeid) {
		using arc: support.Arc,
		value:     T, // Cell: single-thread. Owned.
	}

	// One strong reference; release it with `support.arc_release`. `destroy`
	// frees what the value owns.
	shared_cell :: proc {
		shared_cell_plain,
		shared_cell_destroy,
	}

	shared_cell_plain :: proc(value: $T) -> ^Shared_Cell(T) {
		return support.arc_create(Shared_Cell(T){value = value})
	}

	shared_cell_destroy :: proc(value: $T, $destroy: proc(value: ^T)) -> ^Shared_Cell(T) {
		return support.arc_create(Shared_Cell(T){value = value}, proc(self: ^Shared_Cell(T)) {destroy(&self.value)})
	}

	Shared_Errors :: Shared_Cell([dynamic]Resource_Error)

	Shared_Response :: Shared_Cell(Response)

	// Takes ownership of `response`.
	shared_response_set :: proc(cell: ^Shared_Response, response: Response) {
		response_destroy(&cell.value)
		cell.value = response
	}

	Shared_Strings :: Shared_Cell([dynamic]string)

	strings_destroy :: proc(list: ^[dynamic]string) {
		for s in list {
			delete(s)
		}
		delete(list^)
	}

	Shared_Database_Worker :: Shared_Cell(Database_Worker)

	// What answers the requests of a kind. The caller owns the response.
	Answer_Fn :: support.Closure(proc(env: rawptr, resource: ^Resource) -> Response)

	// What a test checks of a request.
	Check_Fn :: support.Closure(proc(env: rawptr, resource: ^Resource))

	// A test handle as a closure's environment.
	t_of :: proc(env: rawptr) -> ^testing.T {
		return (^^testing.T)(env)^
	}

	// Forwards to an observer that a test keeps.
	Shared :: struct {
		using arc:               support.Arc,
		offline_region_observer: Offline_Region_Observer,
		observer:                ^Offline_Region_Observer, // Strong.
	}

	@(rodata)
	shared_vtable := Offline_Region_Observer_VTable {
		status_changed = shared_status_changed,
		response_error = shared_response_error,
	}

	// A strong reference. Takes ownership of `observer`.
	shared_create :: proc(observer: ^Offline_Region_Observer) -> ^Offline_Region_Observer {
		self := support.arc_create(Shared{observer = observer}, shared_destroy)
		self.offline_region_observer = {
			owner  = &self.arc,
			vtable = &shared_vtable,
		}
		return &self.offline_region_observer
	}

	// For the last `arc_release`.
	shared_destroy :: proc(self: ^Shared) {
		offline_region_observer_release(self.observer)
	}

	shared_status_changed :: proc(observer: ^Offline_Region_Observer, status: Offline_Region_Status) {
		self := container_of(observer, Shared, "offline_region_observer")
		offline_region_observer_status_changed(self.observer, status)
	}

	shared_response_error :: proc(observer: ^Offline_Region_Observer, error: Resource_Error) {
		self := container_of(observer, Shared, "offline_region_observer")
		offline_region_observer_response_error(self.observer, error)
	}

	// A download in the test's worker.
	Test_Download :: struct {
		worker: ^Shared_Database_Worker, // Strong.
		queue:  Database_Queue, // Owned.
		id:     i64,
	}

	// The download stays in the worker.
	test_download_destroy :: proc(self: ^Test_Download) {
		support.arc_release(self.worker)
		queue_destroy(&self.queue)
		self^ = {}
	}

	// The download and the worker's database, valid until the download's work
	// runs again.
	test_download_get :: proc(self: ^Test_Download) -> (download: ^Offline_Download, db: ^Offline_Database) {
		worker := &self.worker.value
		downloads, has_downloads := &worker.downloads.?
		assert(has_downloads, "downloads")
		download = downloads_get(downloads, self.id)
		assert(download != nil, "the download")
		return download, &worker.db
	}

	// Takes ownership of `observer`, a strong reference or nil.
	test_download_set_observer :: proc(self: ^Test_Download, observer: ^Offline_Region_Observer) {
		boxed := shared_create(observer) if observer != nil else nil
		download, _ := test_download_get(self)
		offline_download_set_observer(download, boxed)
	}

	test_download_set_state :: proc(self: ^Test_Download, state: Offline_Region_Download_State) {
		download, _ := test_download_get(self)
		offline_download_set_state(download, state)
	}

	test_download_status :: proc(self: ^Test_Download) -> Offline_Region_Status {
		return offline_download_status(test_download_get(self))
	}

	test_download_set_maximum_concurrent_requests :: proc(self: ^Test_Download, maximum: u32) {
		download, _ := test_download_get(self)
		offline_download_set_maximum_concurrent_requests(download, maximum)
	}

	// A handle for the download's observer, which reaches the download in a
	// task of the test's loop, after the download's work in progress. Free it
	// with `later_download_destroy`.
	test_download_downgrade :: proc(self: ^Test_Download) -> Later_Download {
		return {queue = queue_clone(&self.queue), id = self.id}
	}

	// What an observer does to its download, in a task.
	Later_Download :: struct {
		queue: Database_Queue, // Owned.
		id:    i64,
	}

	// Free it with `later_download_destroy`.
	later_download_clone :: proc(self: ^Later_Download) -> Later_Download {
		return {queue = queue_clone(&self.queue), id = self.id}
	}

	later_download_destroy :: proc(self: ^Later_Download) {
		queue_destroy(&self.queue)
		self^ = {}
	}

	later_download_set_state :: proc(self: ^Later_Download, state: Offline_Region_Download_State) {
		Captured :: struct {
			id:    i64,
			state: Offline_Region_Download_State,
		}
		queue_post(
			&self.queue,
			support.task_make(Captured{self.id, state}, proc(captured: ^Captured, worker: ^Database_Worker) {
					if downloads, ok := &worker.downloads.?; ok {
						if download := downloads_get(downloads, captured.id); download != nil {
							offline_download_set_state(download, captured.state)
						}
					}
				}),
		)
	}

	// An observer that runs the closures a test gives it.
	Observer :: struct {
		using arc:               support.Arc,
		offline_region_observer: Offline_Region_Observer,
		status_changed_fn:       Maybe(support.Closure(proc(env: rawptr, status: Offline_Region_Status))), // Owned.
		response_error_fn:       Maybe(support.Closure(proc(env: rawptr, error: Resource_Error))), // Owned.
	}

	@(rodata)
	observer_vtable := Offline_Region_Observer_VTable {
		status_changed = observer_status_changed,
		response_error = observer_response_error,
	}

	// A strong reference. Takes ownership of the closures.
	observer_create :: proc(observer: Observer) -> ^Offline_Region_Observer {
		self := support.arc_create(observer, observer_destroy)
		self.offline_region_observer = {
			owner  = &self.arc,
			vtable = &observer_vtable,
		}
		return &self.offline_region_observer
	}

	// For the last `arc_release`.
	observer_destroy :: proc(self: ^Observer) {
		if f, ok := &self.status_changed_fn.?; ok {
			support.closure_destroy(f)
		}
		if f, ok := &self.response_error_fn.?; ok {
			support.closure_destroy(f)
		}
	}

	observer_status_changed :: proc(observer: ^Offline_Region_Observer, status: Offline_Region_Status) {
		self := container_of(observer, Observer, "offline_region_observer")
		if f, ok := self.status_changed_fn.?; ok {
			f.call(f.env, status)
		}
	}

	observer_response_error :: proc(observer: ^Offline_Region_Observer, error: Resource_Error) {
		self := container_of(observer, Observer, "offline_region_observer")
		if f, ok := self.response_error_fn.?; ok {
			f.call(f.env, error)
		}
	}

	// A response of the fixture at `path`, adding its stored size to `size`.
	// Free it with `response_destroy`.
	fixture_response :: proc(size: ^Shared_Cell(u64), path: string) -> Response {
		data := read_fixture(path)
		size.value += stored_size(data[:])
		return response_ok(mln_wire.shared_bytes_create(data))
	}

	// The test thread's loop: the database queue running on the test's worker.
	Test_Loop :: struct {
		queue:  Database_Queue, // Owned.
		worker: ^Shared_Database_Worker, // Strong.
	}

	// Free it with `test_loop_destroy`.
	test_loop_clone :: proc(self: ^Test_Loop) -> Test_Loop {
		return {queue = queue_clone(&self.queue), worker = support.arc_clone(self.worker)}
	}

	test_loop_destroy :: proc(self: ^Test_Loop) {
		queue_destroy(&self.queue)
		support.arc_release(self.worker)
		self^ = {}
	}

	test_loop_run :: proc(self: ^Test_Loop) {
		queue_run(&self.queue, &self.worker.value)
	}

	test_loop_run_once :: proc(self: ^Test_Loop) -> bool {
		return queue_run_once(&self.queue, &self.worker.value)
	}

	test_loop_stop :: proc(self: ^Test_Loop) {
		queue_stop(&self.queue)
	}

	// Runs `f` in a later turn of the loop. Takes ownership of `f`.
	test_loop_schedule :: proc(self: ^Test_Loop, f: support.Job) {
		queue_post(&self.queue, support.task_make(f, proc(f: ^support.Job, _: ^Database_Worker) {
				support.job_run(f)
			}, proc(f: ^support.Job) {
				support.job_discard(f)
			}))
	}

	// Free it with `offline_test_destroy`.
	Offline_Test :: struct {
		run_loop:    Test_Loop, // Owned.
		file_source: ^Stub_File_Source, // Strong.
		worker:      ^Shared_Database_Worker, // Strong.
		queue:       Database_Queue, // Owned.
		size:        ^Shared_Cell(u64), // Strong.
	}

	// The downloads go first: an observer that a download holds may hold the
	// test's loop, and with it the worker that holds the download, a cycle.
	offline_test_destroy :: proc(self: ^Offline_Test) {
		if downloads, ok := &self.worker.value.downloads.?; ok {
			downloads_clear(downloads)
		}
		test_loop_destroy(&self.run_loop)
		support.arc_release(self.file_source)
		support.arc_release(self.worker)
		queue_destroy(&self.queue)
		support.arc_release(self.size)
		self^ = {}
	}

	offline_test_make :: proc() -> Offline_Test {
		return offline_test_with_path(":memory:")
	}

	offline_test_with_path :: proc(path: string) -> Offline_Test {
		tasks := queue_make(Database_Worker)
		file_source := stub_file_source_on_queue(&tasks, .Asynchronous)
		worker := shared_cell(
			database_worker_make(
				&tasks,
				path,
				false,
				Offline_Worker_Config{network = &support.arc_clone(file_source).file_source, registry = registry()},
			),
			database_worker_destroy,
		)
		return {
			run_loop = {queue = queue_clone(&tasks), worker = support.arc_clone(worker)},
			file_source = file_source,
			worker = worker,
			queue = tasks,
			size = shared_cell(u64(0)),
		}
	}

	// Borrowed: valid while the test lives.
	offline_test_db :: proc(self: ^Offline_Test) -> ^Offline_Database {
		return &self.worker.value.db
	}

	// Adds the download of `region_id` over `file_source` to the worker. Takes
	// ownership of `definition`, and of `file_source`, a strong reference. Free
	// the result with `test_download_destroy`.
	offline_test_add_download :: proc(
		self: ^Offline_Test,
		region_id: i64,
		definition: Offline_Region_Definition,
		file_source: ^File_Source,
	) -> Test_Download {
		return add_download_with(self, region_id, definition, file_source, registry())
	}

	// `offline_test_add_download` against `registry_`, whose strong reference
	// it takes over.
	add_download_with :: proc(
		self: ^Offline_Test,
		region_id: i64,
		definition: Offline_Region_Definition,
		file_source: ^File_Source,
		registry_: ^Registry,
	) -> Test_Download {
		download := offline_download_make(region_id, definition, file_source, queue_clone(&self.queue), registry_)
		downloads, has_downloads := &self.worker.value.downloads.?
		assert(has_downloads, "downloads")
		downloads_insert(downloads, download)
		return {worker = support.arc_clone(self.worker), queue = queue_clone(&self.queue), id = region_id}
	}

	// The caller owns the region.
	offline_test_create_region :: proc(self: ^Offline_Test) -> (region: Offline_Region, err: Database_Error) {
		definition := pyramid("", hull({1.0, 2.0}, {3.0, 4.0}), 5.0, 6.0, true)
		defer offline_region_definition_destroy(&definition)
		return offline_database_create_region(offline_test_db(self), &definition, nil)
	}

	// The caller owns the response.
	offline_test_response :: proc(self: ^Offline_Test, path: string) -> Response {
		return fixture_response(self.size, path)
	}

	// Takes ownership of `f`.
	offline_test_respond :: proc(self: ^Offline_Test, kind: Kind, f: Answer_Fn) {
		stub_file_source_set_response(
			self.file_source,
			kind,
			support.closure_create(f, proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
					f := (^Answer_Fn)(env)
					return f.call(f.env, resource)
				}, support.closure_destroy),
		)
	}

	// A responder that returns the fixture at `path`, a constant. Takes ownership
	// of `check`.
	offline_test_respond_with :: proc(self: ^Offline_Test, kind: Kind, path: string, check: Check_Fn) {
		Captured :: struct {
			size:  ^Shared_Cell(u64), // Strong.
			path:  string,
			check: Check_Fn, // Owned.
		}
		offline_test_respond(
			self,
			kind,
			support.closure_create(
				Captured{support.arc_clone(self.size), path, check},
				proc(env: rawptr, resource: ^Resource) -> Response {
					captured := (^Captured)(env)
					captured.check.call(captured.check.env, resource)
					return fixture_response(captured.size, captured.path)
				},
				proc(captured: ^Captured) {
					support.arc_release(captured.size)
					support.closure_destroy(&captured.check)
				},
			),
		)
	}

	// Free it with `test_download_destroy`, as the download of
	// `offline_test_download_with_zoom`.
	offline_test_download :: proc(
		self: ^Offline_Test,
		region_id: i64,
		style_url: string,
		include_ideographs: bool,
	) -> Test_Download {
		return offline_test_download_with_zoom(
			self,
			region_id,
			style_url,
			0.0,
			0.0,
			include_ideographs,
			face(self.file_source),
		)
	}

	// Takes ownership of `file_source`, a strong reference.
	offline_test_download_with_zoom :: proc(
		self: ^Offline_Test,
		region_id: i64,
		style_url: string,
		min_zoom, max_zoom: f64,
		include_ideographs: bool,
		file_source: ^File_Source,
	) -> Test_Download {
		return offline_test_add_download(
			self,
			region_id,
			pyramid(style_url, mln_style.LAT_LNG_BOUNDS_WORLD, min_zoom, max_zoom, include_ideographs),
			file_source,
		)
	}

	// `source` as a `File_Source`: a new strong reference.
	face :: proc(source: ^Stub_File_Source) -> ^File_Source {
		return &support.arc_clone(source).file_source
	}

	// Each corner is a latitude and a longitude.
	hull :: proc(south_west, north_east: [2]f64) -> mln_style.Lat_Lng_Bounds {
		a, a_err := mln_style.lat_lng_make(south_west[0], south_west[1])
		b, b_err := mln_style.lat_lng_make(north_east[0], north_east[1])
		assert(a_err == nil && b_err == nil)
		return mln_style.lat_lng_bounds_hull(a, b)
	}

	// Free it with `offline_region_definition_destroy`.
	pyramid :: proc(
		style_url: string,
		bounds: mln_style.Lat_Lng_Bounds,
		min_zoom, max_zoom: f64,
		include_ideographs: bool,
	) -> Offline_Region_Definition {
		definition, err := offline_tile_pyramid_region_definition_make(
			style_url,
			bounds,
			min_zoom,
			max_zoom,
			1.0,
			include_ideographs,
		)
		assert(err == nil)
		return definition
	}

	// The caller owns the region.
	created_region :: proc(t: ^testing.T, test: ^Offline_Test, loc := #caller_location) -> Offline_Region {
		region, err := offline_test_create_region(test)
		if err != nil {
			testing.fail_now(t, "region", loc)
		}
		return region
	}

	// Takes ownership of both.
	put :: proc(test: ^Offline_Test, resource: Resource, response: Response) {
		resource, response := resource, response
		defer resource_destroy(&resource)
		defer response_destroy(&response)
		offline_database_put(offline_test_db(test), &resource, &response)
	}

	// Takes ownership of both.
	put_region_resource :: proc(test: ^Offline_Test, region_id: i64, resource: Resource, response: Response) {
		resource, response := resource, response
		defer resource_destroy(&resource)
		defer response_destroy(&response)
		offline_database_put_region_resource(offline_test_db(test), region_id, &resource, &response)
	}

	// Takes ownership of `resource`. The caller owns the response.
	get_stored :: proc(t: ^testing.T, test: ^Offline_Test, resource: Resource, loc := #caller_location) -> Response {
		resource := resource
		defer resource_destroy(&resource)
		response, ok := offline_database_get(offline_test_db(test), &resource)
		testing.expect(t, ok, "stored", loc = loc)
		return response
	}

	// The response's data as text. Borrowed: valid while `response` holds the
	// data.
	data_of :: proc(t: ^testing.T, response: ^Response, loc := #caller_location) -> string {
		data := response_data(response)
		if !testing.expect(t, data != nil, "data", loc = loc) {
			return ""
		}
		return string(data.bytes[:])
	}

	STYLE_URL :: "http://127.0.0.1:3000/style.json"
	TILES :: "http://127.0.0.1:3000/{z}-{x}-{y}.vector.pbf"

	// Free it with `delete`.
	read_fixture :: proc(path: string) -> [dynamic]u8 {
		file := fixture(fmt.tprintf("offline_download/%s", path))
		data, err := os.read_entire_file(file, context.allocator)
		fmt.assertf(err == nil, "Cannot read file %s: %s", file, os.error_string(err))
		defer delete(data)
		return slice.clone_to_dynamic(data)
	}

	// Every request of an offline download has low priority and offline
	// usage.
	assert_offline :: proc(t: ^testing.T, resource: ^Resource, loc := #caller_location) {
		testing.expectf(t, resource.priority == .Low && resource.usage == .Offline, "%s", resource.url, loc = loc)
	}

	// `assert_offline` as a check.
	check_offline :: proc(t: ^testing.T) -> Check_Fn {
		return support.closure_create(t, proc(env: rawptr, resource: ^Resource) {
			assert_offline(t_of(env), resource)
		})
	}

	check_style_url :: proc(t: ^testing.T) -> Check_Fn {
		return support.closure_create(t, proc(env: rawptr, resource: ^Resource) {
			testing.expect_value(t_of(env), resource.url, STYLE_URL)
		})
	}

	// Checks that the request is offline and of one of `urls`, constants under
	// `http://127.0.0.1:3000/`.
	check_one_of :: proc(t: ^testing.T, urls: [2]string) -> Check_Fn {
		Captured :: struct {
			t:    ^testing.T,
			urls: [2]string,
		}
		return support.closure_create(Captured{t, urls}, proc(env: rawptr, resource: ^Resource) {
			captured := (^Captured)(env)
			assert_offline(captured.t, resource)
			known := false
			for url in captured.urls {
				known ||= fmt.tprintf("http://127.0.0.1:3000/%s", url) == resource.url
			}
			testing.expectf(captured.t, known, "%s", resource.url)
		})
	}

	// Answers style.json, and every resource it or the other fixture styles
	// name, with the fixtures, and checks that each request is one of theirs.
	respond_to_full_style :: proc(t: ^testing.T, test: ^Offline_Test) {
		offline_test_respond_with(
			test,
			.Style,
			"style.json",
			support.closure_create(t, proc(env: rawptr, resource: ^Resource) {
					assert_offline(t_of(env), resource)
					testing.expect_value(t_of(env), resource.url, STYLE_URL)
				}),
		)
		offline_test_respond_with(test, .Sprite_Image, "sprite.png", check_one_of(t, {"sprite.png", "sprite@2x.png"}))
		offline_test_respond_with(
			test,
			.Sprite_JSON,
			"sprite.json",
			check_one_of(t, {"sprite.json", "sprite@2x.json"}),
		)
		offline_test_respond_with(test, .Image, "radar.gif", check_one_of(t, {"radar.gif", "radar.gif"}))
		offline_test_respond_with(test, .Glyphs, "glyph.pbf", check_offline(t))
		Captured :: struct {
			t:    ^testing.T,
			size: ^Shared_Cell(u64), // Strong.
		}
		offline_test_respond(
			test,
			.Source,
			support.closure_create(
				Captured{t, support.arc_clone(test.size)},
				proc(env: rawptr, resource: ^Resource) -> Response {
					captured := (^Captured)(env)
					assert_offline(captured.t, resource)
					switch resource.url {
					case "http://127.0.0.1:3000/streets.json":
						return fixture_response(captured.size, "streets.json")
					case "http://127.0.0.1:3000/geojson.json":
						return fixture_response(captured.size, "geojson.json")
					}
					testing.fail_now(captured.t, resource.url)
				},
				proc(env: ^Captured) {
					support.arc_release(env.size)
				},
			),
		)
		offline_test_respond_with(
			test,
			.Tile,
			"0-0-0.vector.pbf",
			support.closure_create(t, proc(env: rawptr, resource: ^Resource) {
					assert_offline(t_of(env), resource)
					tile_data, ok := resource.tile_data.?
					testing.expect(t_of(env), ok, "tile data")
					testing.expect_value(t_of(env), tile_data.url_template, TILES)
				}),
		)
	}

	// Puts a tile of `TILES` in the ambient cache.
	put_tile :: proc(test: ^Offline_Test, x, y: u32, z: u8) {
		put(test, xyz_tile(TILES, x, y, z), offline_test_response(test, "0-0-0.vector.pbf"))
	}

	// Helpers

	connection_error :: proc() -> Response {
		return response_error(resource_error_make(.Connection, "connection error"))
	}

	// The size the database stores `data` in.
	stored_size :: proc(data: []u8) -> u64 {
		compressed, err := compress(data)
		defer delete(compressed)
		assert(err == nil)
		return min(u64(len(data)), u64(len(compressed)))
	}

	// Copies `data`.
	with_data :: proc(data: string) -> Response {
		return response_ok(mln_wire.shared_bytes_create(slice.clone_to_dynamic(transmute([]u8)data)))
	}

	no_content :: proc() -> Response {
		return response_no_content()
	}

	not_found :: proc() -> Response {
		return response_not_found("")
	}

	hours_from_now :: proc(hours: i64) -> Timestamp {
		return Timestamp(i64(now()) + hours * 3600)
	}

	// Free it with `resource_destroy`.
	xyz_tile :: proc(url_template: string, x, y: u32, z: u8) -> Resource {
		return resource_tile(url_template, 1.0, x, y, z, tile_addressing_from_scheme(.Xyz), .Mvt, .All)
	}

	// Free it with `offline_region_definition_destroy`.
	world_at_zoom :: proc(max_zoom: f64) -> Offline_Region_Definition {
		return pyramid(STYLE_URL, mln_style.LAT_LNG_BOUNDS_WORLD, 0.0, max_zoom, false)
	}

	// Takes ownership of `response`.
	answer_clones :: proc(response: Response) -> Answer_Fn {
		return support.closure_create(response, proc(env: rawptr, _: ^Resource) -> Response {
				return response_clone((^Response)(env))
			}, response_destroy)
	}

	// Takes ownership of `body`, a strong reference.
	answer_current :: proc(body: ^Shared_Response) -> Answer_Fn {
		return support.closure_create(body, proc(env: rawptr, _: ^Resource) -> Response {
			return response_clone(&(^^Shared_Response)(env)^.value)
		}, proc(env: ^^Shared_Response) {
			support.arc_release(env^)
		})
	}

	// Runs `download` until it goes inactive, and returns its last active
	// status. Collects the errors the download reports in `errors`, and fails
	// on any if it's nil. Takes ownership of `errors`, a strong reference.
	run_until_inactive :: proc(
		t: ^testing.T,
		test: ^Offline_Test,
		download: ^Test_Download,
		errors: ^Shared_Errors,
	) -> Offline_Region_Status {
		On_Error :: struct {
			t:      ^testing.T,
			errors: ^Shared_Errors, // Strong; may be nil.
		}
		On_Status :: struct {
			last: ^Shared_Cell(Offline_Region_Status), // Strong.
			stop: Test_Loop, // Owned.
		}
		completed := shared_cell(Offline_Region_Status{})
		defer support.arc_release(completed)
		observer := Observer {
			response_error_fn = support.closure_create(On_Error{t, errors}, proc(env: rawptr, error: Resource_Error) {
				captured := (^On_Error)(env)
				if captured.errors != nil {
					append(&captured.errors.value, resource_error_clone(error))
				} else {
					testing.expectf(captured.t, false, "unexpected error: %s", error.message)
				}
			}, proc(env: ^On_Error) {
				support.arc_release(env.errors)
			}),
			status_changed_fn = support.closure_create(
				On_Status{support.arc_clone(completed), test_loop_clone(&test.run_loop)},
				proc(env: rawptr, status: Offline_Region_Status) {
					captured := (^On_Status)(env)
					if status.download_state == .Active {
						captured.last.value = status
					} else {
						test_loop_stop(&captured.stop)
					}
				},
				proc(captured: ^On_Status) {
					support.arc_release(captured.last)
					test_loop_destroy(&captured.stop)
				},
			),
		}
		test_download_set_observer(download, observer_create(observer))
		test_download_set_state(download, .Active)
		test_loop_run(&test.run_loop)
		return completed.value
	}

	// Runs a download of `region_id` until it goes inactive, and returns its
	// last active status. The completed counts and sizes that the database
	// reports afterwards must match it. Takes ownership of `definition`, and of
	// `errors` as `run_until_inactive` does.
	download_until_inactive :: proc(
		t: ^testing.T,
		test: ^Offline_Test,
		region_id: i64,
		definition: Offline_Region_Definition,
		errors: ^Shared_Errors,
		loc := #caller_location,
	) -> Offline_Region_Status {
		download := offline_test_add_download(test, region_id, definition, face(test.file_source))
		defer test_download_destroy(&download)
		completed := run_until_inactive(t, test, &download, errors)
		testing.expect(t, offline_region_status_complete(&completed), loc = loc)
		stored := test_download_status(&download)
		testing.expect_value(t, stored.completed_resource_count, completed.completed_resource_count, loc)
		testing.expect_value(t, stored.completed_resource_size, completed.completed_resource_size, loc)
		testing.expect_value(t, stored.completed_tile_count, completed.completed_tile_count, loc)
		testing.expect_value(t, stored.completed_tile_size, completed.completed_tile_size, loc)
		return completed
	}

	invalidate_region :: proc(t: ^testing.T, test: ^Offline_Test, region_id: i64, loc := #caller_location) {
		testing.expect(t, offline_database_invalidate_region(offline_test_db(test), region_id) == nil, loc = loc)
	}

	// In temp memory.
	inline_source_style :: proc(tile_url: string) -> string {
		return strings.concatenate(
			{`{"version":8,"sources":{"inline":{"type":"vector","tiles":["`, tile_url, `"]}},"layers":[]}`},
			context.temp_allocator,
		)
	}

	TILE_JSON_SOURCE_STYLE :: `{"version":8,"sources":{"remote":{"type":"vector","url":"http://127.0.0.1:3000/tiles.json"}},"layers":[]}`

	// In temp memory.
	tile_json :: proc(tile_url: string) -> string {
		return strings.concatenate({`{"tilejson":"2.1.0","tiles":["`, tile_url, `"]}`}, context.temp_allocator)
	}

	// The status of the region `region_id` as the database reports it while no
	// download runs.
	stored_status :: proc(test: ^Offline_Test, region_id: i64) -> Offline_Region_Status {
		download := offline_test_add_download(test, region_id, world_at_zoom(0.0), face(test.file_source))
		defer test_download_destroy(&download)
		return test_download_status(&download)
	}

	// Release it with `support.arc_release`.
	collect_errors :: proc() -> ^Shared_Errors {
		return shared_cell(make([dynamic]Resource_Error), proc(errors: ^[dynamic]Resource_Error) {
			support.destroy_all(errors[:], resource_error_destroy)
			delete(errors^)
		})
	}

	// A tile's column, row and zoom.
	Stored_Tile :: struct {
		x, y: u32,
		z:    u8,
	}

	// A download fetches the style and everything it names: sprites, glyphs,
	// images, sources and tiles, and counts each once, the tiles already
	// stored too.
	@(test)
	offline__tests__offline_download__a_download_fetches_what_its_style_names :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			style:              string,
			include_ideographs: bool,
			zoom:               f64,
			stored_tiles:       []Stored_Tile,
			resources:          u64,
			tiles:              u64,
		}
		glyph_ranges := u64(NON_IDEOGRAPH_GLYPH_RANGES_PER_FONT_STACK)
		cases := [?]Case {
			{"empty.style.json", false, 0.0, {}, 1, 0},
			{"inline_source.style.json", true, 0.0, {}, 2, 1},
			{"geojson_source.style.json", false, 0.0, {}, 2, 0},
			// 256 glyph ranges, 2 sprite images, 2 sprite JSONs, a tile, the
			// style, a source and an image.
			{"style.json", true, 0.0, {}, 256 + 8, 1},
			{"style.json", false, 0.0, {}, glyph_ranges + 8, 1},
			{"inline_source.style.json", false, 0.0, {{0, 0, 0}}, 2, 1},
			// More resources stored than requests may be in flight.
			{"inline_source.style.json", true, 1.0, {{0, 0, 1}, {0, 1, 1}, {1, 0, 1}, {1, 1, 1}}, 5, 4},
		}
		for case_ in cases {
			test := offline_test_make()
			defer offline_test_destroy(&test)
			region := created_region(t, &test)
			defer offline_region_destroy(&region)
			respond_to_full_style(t, &test)
			offline_test_respond_with(&test, .Style, case_.style, check_style_url(t))
			for tile in case_.stored_tiles {
				put_tile(&test, tile.x, tile.y, tile.z)
			}
			download := offline_test_add_download(
				&test,
				region.id,
				pyramid(STYLE_URL, mln_style.LAT_LNG_BOUNDS_WORLD, case_.zoom, case_.zoom, case_.include_ideographs),
				face(test.file_source),
			)
			defer test_download_destroy(&download)
			test_download_set_maximum_concurrent_requests(&download, 2)

			status := run_until_inactive(t, &test, &download, nil)
			testing.expectf(
				t,
				offline_region_status_complete(&status) && status.required_resource_count_is_precise,
				"%v",
				case_,
			)
			testing.expectf(
				t,
				status.completed_resource_count == case_.resources && status.completed_tile_count == case_.tiles,
				"%v: %v",
				case_,
				status,
			)
			testing.expectf(t, status.completed_tile_count == status.required_tile_count, "%v: %v", case_, status)
			testing.expectf(
				t,
				status.completed_resource_size == test.size.value,
				"%v: %v, not %d",
				case_,
				status,
				test.size.value,
			)
			// Inactive, the database reports the same.
			stored := test_download_status(&download)
			testing.expectf(t, stored.download_state == .Inactive, "%v", case_)
			stored.download_state = .Active
			testing.expectf(t, status == stored, "%v: %v, not %v", case_, status, stored)
		}
	}

	// The URL template of the tiles of `identity_style`'s source.
	IDENTITY_TILES :: TILES

	// A style drawn in the identity projection, whose one source has tiles up
	// to zoom `max_zoom` at the URL template `tiles`.
	identity_style :: proc(tiles: string, max_zoom: u8) -> Response {
		return with_data(
			strings.concatenate(
				{
					`{"version": 8, "projection": {"type": "identity"},
                "sources": {"inline": {"type": "vector", "minzoom": 0, "maxzoom": `,
					fmt.tprint(max_zoom),
					`, "tiles": ["`,
					tiles,
					`"]}},
                "layers": [{"id": "fill", "type": "fill", "source": "inline", "source-layer": "water"}]}`,
				},
				context.temp_allocator,
			),
		)
	}

	Shared_Resources :: Shared_Cell([dynamic]Resource)

	resources_destroy :: proc(resources: ^[dynamic]Resource) {
		support.destroy_all(resources[:], resource_destroy)
		delete(resources^)
		resources^ = nil
	}

	// The tile resources that a download of `definition` with the identity
	// style, its tiles at `tiles` up to zoom 15, fetches, which are as many as
	// its status requires. Takes ownership of `definition`. Free the result with
	// `resources_destroy`.
	downloaded_tile_resources :: proc(
		t: ^testing.T,
		test: ^Offline_Test,
		definition: Offline_Region_Definition,
		tiles: string,
	) -> [dynamic]Resource {
		Captured :: struct {
			fetched: ^Shared_Resources, // Strong.
			size:    ^Shared_Cell(u64), // Strong.
		}
		region := created_region(t, test)
		defer offline_region_destroy(&region)
		download := offline_test_add_download(test, region.id, definition, face(test.file_source))
		defer test_download_destroy(&download)
		offline_test_respond(test, .Style, answer_clones(identity_style(tiles, 15)))
		fetched := shared_cell(make([dynamic]Resource), resources_destroy)
		defer support.arc_release(fetched)
		offline_test_respond(
			test,
			.Tile,
			support.closure_create(
				Captured{support.arc_clone(fetched), support.arc_clone(test.size)},
				proc(env: rawptr, resource: ^Resource) -> Response {
					captured := (^Captured)(env)
					append(&captured.fetched.value, resource_clone(resource))
					return fixture_response(captured.size, "0-0-0.vector.pbf")
				},
				proc(captured: ^Captured) {
					support.arc_release(captured.fetched)
					support.arc_release(captured.size)
				},
			),
		)
		run_until_inactive(t, test, &download, nil)

		// The test takes them.
		resources := fetched.value
		fetched.value = make([dynamic]Resource)
		testing.expect_value(t, test_download_status(&download).required_tile_count, u64(len(resources)))
		return resources
	}

	// A region covers the tiles of its style's projection's grid, not
	// Mercator's.
	@(test)
	offline__tests__offline_download__a_download_covers_the_grid_of_a_registered_projection :: proc(t: ^testing.T) {
		testkit.begin(t)
		// From 60 to 80 N and 0 to 30 E is inside tile 2/2/0 of the identity
		// grid; in Mercator it reaches into 2/2/1.
		bounds := hull({60.0, 0.0}, {80.0, 30.0})
		// 10 E, 50 N is in tile 2/2/0 of the identity grid and in 2/2/1 of
		// Mercator's.
		geometry, err := offline_geometry_region_definition_make(
			STYLE_URL,
			geo_types.point_make(f64(10.0), 50.0),
			2.0,
			2.0,
			1.0,
			false,
		)
		testing.expect(t, err == nil)

		for definition, i in ([2]Offline_Region_Definition{pyramid(STYLE_URL, bounds, 2.0, 2.0, false), geometry}) {
			test := offline_test_make()
			defer offline_test_destroy(&test)
			resources := downloaded_tile_resources(t, &test, definition, IDENTITY_TILES)
			defer resources_destroy(&resources)
			if testing.expectf(t, len(resources) == 1, "%d tiles of definition %d", len(resources), i) {
				tile, ok := resources[0].tile_data.?
				testing.expect(t, ok, "tile data")
				testing.expectf(t, tile.z == 2 && tile.x == 2 && tile.y == 0, "%v of definition %d", tile, i)
			}
		}
	}

	@(test)
	offline__tests__offline_download__a_tiles_bbox_is_in_the_registered_projections_units :: proc(t: ^testing.T) {
		testkit.begin(t)
		test := offline_test_make()
		defer offline_test_destroy(&test)
		definition := pyramid(STYLE_URL, hull({60.0, 0.0}, {80.0, 30.0}), 2.0, 2.0, false)

		// Tile 2/2/0 of the identity spans 0 to 45 E and 45 to 90 N, in degrees
		// as the identity's units; in EPSG:3857 meters it would be the box of
		// Mercator's tile 2/2/0.
		resources := downloaded_tile_resources(t, &test, definition, "http://127.0.0.1:3000/tile?bbox={bbox}")
		defer resources_destroy(&resources)
		if testing.expect_value(t, len(resources), 1) {
			testing.expect_value(t, resources[0].url, "http://127.0.0.1:3000/tile?bbox=0,45,45,90")
		}
	}

	// The status counts the tiles that the region's zooms and bounds take of
	// its style's sources, in their projection's grid, before the download
	// runs.
	@(test)
	offline__tests__offline_download__the_required_tile_count_follows_the_zooms_and_the_grid :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			label:      string,
			definition: Offline_Region_Definition, // Owned.
			stored:     []Offline_Download_Buffer, // The items are Owned.
			tiles:      u64,
		}
		test := offline_test_make()
		defer offline_test_destroy(&test)
		world_tiles := u64(0)
		for z in uint(0) ..= 15 {
			world_tiles += u64(1) << (2 * z)
		}
		cases := [6]Case {
			// One tile at z14, and one at the source's max zoom, z15.
			{
				"a speck to an infinite max zoom",
				pyramid(STYLE_URL, hull({0.5, 0.5}, {0.5001, 0.5001}), 14.0, math.INF_F64, true),
				{
					{resource_style(STYLE_URL), offline_test_response(&test, "style.json")},
					{
						resource_source("http://127.0.0.1:3000/streets.json"),
						offline_test_response(&test, "streets.json"),
					},
				},
				2,
			},
			// The identity grid has 4^z tiles at zoom z.
			{
				"the world in the identity grid",
				pyramid(STYLE_URL, mln_style.LAT_LNG_BOUNDS_WORLD, 0.0, 15.0, true),
				{{resource_style(STYLE_URL), identity_style(IDENTITY_TILES, 15)}},
				world_tiles,
			},
			// A line along 10 N across the identity's square lies in one row
			// of tiles at every zoom: 2^z tiles at zoom z, 2^32 at zoom 32.
			{
				"a row in the identity grid past zoom 31",
				pyramid(STYLE_URL, hull({10.0, -90.0}, {10.0, 90.0}), 0.0, 32.0, true),
				{{resource_style(STYLE_URL), identity_style(IDENTITY_TILES, 32)}},
				(1 << 33) - 1,
			},
			// Past the source's last zoom, z15, the map shows the speck from
			// z15's tile; below its first, z5, nothing.
			{
				"a speck past the source's last zoom",
				pyramid(STYLE_URL, hull({0.5, 0.5}, {0.5001, 0.5001}), 18.0, 20.0, true),
				{{resource_style(STYLE_URL), identity_style(IDENTITY_TILES, 15)}},
				1,
			},
			{
				"the world before the source's first zoom",
				pyramid(STYLE_URL, mln_style.LAT_LNG_BOUNDS_WORLD, 0.0, 4.0, true),
				{
					{
						resource_style(STYLE_URL),
						with_data(
							`{"version": 8, "sources": {"inline": {"type": "vector", "minzoom": 5, "maxzoom": 15, "tiles": ["` +
							TILES +
							`"]}},
                        "layers": [{"id": "fill", "type": "fill", "source": "inline", "source-layer": "water"}]}`,
						),
					},
				},
				0,
			},
			// A view at zoom 0 shows 1024 px tiles from zoom 0, as it would
			// from zoom -1.
			{
				"zoom 0 over tiles larger than 512 px",
				pyramid(STYLE_URL, mln_style.LAT_LNG_BOUNDS_WORLD, 0.0, 0.0, true),
				{
					{
						resource_style(STYLE_URL),
						with_data(
							`{"version": 8, "sources": {"inline": {"type": "raster", "tileSize": 1024, "tiles": ["` +
							TILES +
							`"]}},
                        "layers": [{"id": "raster", "type": "raster", "source": "inline"}]}`,
						),
					},
				},
				1,
			},
		}
		for case_ in cases {
			region := created_region(t, &test)
			defer offline_region_destroy(&region)
			download := offline_test_add_download(&test, region.id, case_.definition, face(test.file_source))
			defer test_download_destroy(&download)
			for stored in case_.stored {
				put_region_resource(&test, region.id, stored.resource, stored.response)
			}
			required := test_download_status(&download).required_tile_count
			testing.expectf(t, required == case_.tiles, "%s: %d, not %d", case_.label, required, case_.tiles)
		}
	}

	// Before a download runs, its status counts what the region stores, and
	// what the stored style and sources require: precisely once it has every
	// source.
	@(test)
	offline__tests__offline_download__an_inactive_downloads_status_counts_what_is_stored :: proc(t: ^testing.T) {
		testkit.begin(t)
		// What the region stores, how many of the style and the source, and the
		// counts: completed and required resources, required tiles, and whether
		// the count is precise.
		Counts :: struct {
			completed_resources: u64,
			required_resources:  u64,
			required_tiles:      u64,
			precise:             bool,
		}
		cases := [3]Counts{{0, 1, 0, false}, {1, 263, 0, false}, {2, 264, 1, true}}
		for counts, stored in cases {
			test := offline_test_make()
			defer offline_test_destroy(&test)
			region := created_region(t, &test)
			defer offline_region_destroy(&region)
			download := offline_test_download(&test, region.id, STYLE_URL, true)
			defer test_download_destroy(&download)
			if stored > 0 {
				put_region_resource(
					&test,
					region.id,
					resource_style(STYLE_URL),
					offline_test_response(&test, "style.json"),
				)
			}
			if stored > 1 {
				put_region_resource(
					&test,
					region.id,
					resource_source("http://127.0.0.1:3000/streets.json"),
					offline_test_response(&test, "streets.json"),
				)
			}

			status := test_download_status(&download)
			testing.expect_value(t, status.download_state, Offline_Region_Download_State.Inactive)
			got := Counts {
				status.completed_resource_count,
				status.required_resource_count,
				status.required_tile_count,
				status.required_resource_count_is_precise,
			}
			testing.expectf(t, got == counts, "%d stored: %v, not %v", stored, got, counts)
			testing.expectf(
				t,
				status.completed_resource_size == test.size.value,
				"%d stored: %d, not %d",
				stored,
				status.completed_resource_size,
				test.size.value,
			)
			testing.expect_value(t, status.completed_tile_count, 0)
			testing.expect(t, !offline_region_status_complete(&status))
		}
	}

	expect_held :: proc(t: ^testing.T, source: ^Stub_File_Source, count: int, loc := #caller_location) {
		held := stub_file_source_held(source)
		defer stub_file_source_resources_destroy(&held)
		testing.expect_value(t, len(held), count, loc)
	}

	// Takes the oldest held style request. The caller owns the responder.
	take_style :: proc(t: ^testing.T, source: ^Stub_File_Source, loc := #caller_location) -> Responder {
		resource, responder, ok := stub_file_source_take_first(source, proc(resource: ^Resource) -> bool {
			return resource.kind == .Style
		})
		resource_destroy(&resource)
		if !ok {
			testing.fail_now(t, "a style request", loc)
		}
		return responder
	}

	// A download keeps at most its maximum of requests in flight.
	@(test)
	offline__tests__offline_download__a_download_does_not_flood_the_file_source_with_requests :: proc(t: ^testing.T) {
		testkit.begin(t)
		test := offline_test_make()
		defer offline_test_destroy(&test)
		file_source := stub_file_source_create(.Manual)
		defer support.arc_release(file_source)
		region := created_region(t, &test)
		defer offline_region_destroy(&region)
		download := offline_test_download_with_zoom(&test, region.id, STYLE_URL, 0.0, 0.0, true, face(file_source))
		defer test_download_destroy(&download)

		test_download_set_observer(&download, observer_create(Observer{}))
		test_download_set_state(&download, .Active)
		test_loop_run_once(&test.run_loop)
		expect_held(t, file_source, 1)

		style := take_style(t, file_source)
		defer responder_destroy(&style)
		responder_send(&style, offline_test_response(&test, "style.json"))
		test_loop_run_once(&test.run_loop)
		expect_held(t, file_source, int(DEFAULT_MAXIMUM_CONCURRENT_REQUESTS))
	}

	@(test)
	offline__tests__offline_download__a_download_reports_a_failed_request_and_retries_it :: proc(t: ^testing.T) {
		testkit.begin(t)
		Sized :: struct {
			size: ^Shared_Cell(u64), // Strong.
		}
		Captured :: struct {
			file_source: support.Weak(Stub_File_Source), // Weak.
			size:        ^Shared_Cell(u64), // Strong.
		}
		test := offline_test_make()
		defer offline_test_destroy(&test)
		region := created_region(t, &test)
		defer offline_region_destroy(&region)
		download := offline_test_download(&test, region.id, STYLE_URL, true)
		defer test_download_destroy(&download)
		// The style fails once, then loads.
		offline_test_respond(
			&test,
			.Style,
			support.closure_create(
				Captured{support.arc_downgrade(test.file_source), support.arc_clone(test.size)},
				proc(env: rawptr, _: ^Resource) -> Response {
					captured := (^Captured)(env)
					if file_source := support.weak_upgrade(captured.file_source); file_source != nil {
						defer support.arc_release(file_source)
						stub_file_source_set_response(
							file_source,
							.Style,
							support.closure_create(
								Sized{support.arc_clone(captured.size)},
								proc(env: rawptr, _: ^Resource) -> Maybe(Response) {
									return fixture_response((^Sized)(env).size, "empty.style.json")
								},
								proc(env: ^Sized) {
									support.arc_release(env.size)
								},
							),
						)
					}
					return connection_error()
				},
				proc(captured: ^Captured) {
					support.weak_release(&captured.file_source)
					support.arc_release(captured.size)
				},
			),
		)

		errors := collect_errors()
		defer support.arc_release(errors)
		status := run_until_inactive(t, &test, &download, support.arc_clone(errors))
		if testing.expect_value(t, len(errors.value), 1) {
			testing.expect_value(t, errors.value[0].reason, Reason.Connection)
			testing.expect_value(t, errors.value[0].message, "connection error")
		}
		testing.expect(t, offline_region_status_complete(&status))
		testing.expect_value(t, status.completed_resource_count, 1)
	}

	// A download made again of a completed region reports its progress anew:
	// first the style, whose count of what it requires is imprecise until it
	// is read.
	@(test)
	offline__tests__offline_download__a_completed_region_downloads_again_from_its_stored_style :: proc(t: ^testing.T) {
		testkit.begin(t)
		Statuses :: Shared_Cell([dynamic]Offline_Region_Status)
		Captured :: struct {
			seen: ^Statuses, // Strong.
			stop: Test_Loop, // Owned.
		}
		test := offline_test_make()
		defer offline_test_destroy(&test)
		region := created_region(t, &test)
		defer offline_region_destroy(&region)
		offline_test_respond_with(&test, .Style, "inline_source.style.json", check_style_url(t))
		put_tile(&test, 0, 0, 0)
		download := offline_test_download(&test, region.id, STYLE_URL, true)
		defer test_download_destroy(&download)
		run_until_inactive(t, &test, &download, nil)

		redownload := offline_test_download(&test, region.id, STYLE_URL, false)
		defer test_download_destroy(&redownload)
		statuses := shared_cell(
			make([dynamic]Offline_Region_Status),
			proc(list: ^[dynamic]Offline_Region_Status) {delete(list^)},
		)
		defer support.arc_release(statuses)
		test_download_set_observer(
			&redownload,
			observer_create(
				Observer {
					status_changed_fn = support.closure_create(
						Captured{support.arc_clone(statuses), test_loop_clone(&test.run_loop)},
						proc(env: rawptr, status: Offline_Region_Status) {
							captured := (^Captured)(env)
							status := status
							append(&captured.seen.value, status)
							if offline_region_status_complete(&status) {
								test_loop_stop(&captured.stop)
							}
						},
						proc(captured: ^Captured) {
							support.arc_release(captured.seen)
							test_loop_destroy(&captured.stop)
						},
					),
				},
			),
		)
		test_download_set_state(&redownload, .Active)
		test_loop_run(&test.run_loop)

		Progress :: struct {
			precise:   bool,
			required:  u64,
			completed: u64,
		}
		want := [3]Progress{{false, 1, 0}, {true, 2, 1}, {true, 2, 2}}
		if testing.expectf(t, len(statuses.value) >= 3, "%d statuses", len(statuses.value)) {
			for status, i in statuses.value[:3] {
				testing.expect_value(t, status.download_state, Offline_Region_Download_State.Active)
				testing.expect_value(
					t,
					Progress {
						status.required_resource_count_is_precise,
						status.required_resource_count,
						status.completed_resource_count,
					},
					want[i],
				)
			}
		}
	}

	// A download deactivated from its observer stops; deactivating it again
	// changes nothing.
	@(test)
	offline__tests__offline_download__a_download_deactivated_by_its_observer_stops :: proc(t: ^testing.T) {
		testkit.begin(t)
		Captured :: struct {
			stop:  Test_Loop, // Owned.
			later: Later_Download, // Owned.
			seen:  ^Shared_Cell(int), // Strong.
		}
		test := offline_test_make()
		defer offline_test_destroy(&test)
		region := created_region(t, &test)
		defer offline_region_destroy(&region)
		download := offline_test_download(&test, region.id, STYLE_URL, false)
		defer test_download_destroy(&download)
		// A source whose tiles no file source loads, so that only the
		// deactivation ends the download.
		offline_test_respond(
			&test,
			.Style,
			answer_clones(
				with_data(
					`{"version":8,"sources":{"inline":{"type":"vector","tiles":["maptiler://{z}-{x}-{y}.pbf"]}},"layers":[]}`,
				),
			),
		)

		statuses := shared_cell(0)
		defer support.arc_release(statuses)
		test_download_set_observer(
			&download,
			observer_create(
				Observer {
					status_changed_fn = support.closure_create(
						Captured {
							test_loop_clone(&test.run_loop),
							test_download_downgrade(&download),
							support.arc_clone(statuses),
						},
						proc(env: rawptr, status: Offline_Region_Status) {
							captured := (^Captured)(env)
							captured.seen.value += 1
							if status.download_state == .Inactive {
								test_loop_stop(&captured.stop)
							} else {
								later_download_set_state(&captured.later, .Inactive)
							}
						},
						proc(captured: ^Captured) {
							test_loop_destroy(&captured.stop)
							later_download_destroy(&captured.later)
							support.arc_release(captured.seen)
						},
					),
				},
			),
		)
		test_download_set_state(&download, .Active)
		test_loop_run(&test.run_loop)

		reported := statuses.value
		test_download_set_state(&download, .Inactive)
		for test_loop_run_once(&test.run_loop) {}
		testing.expect_value(t, statuses.value, reported)
		testing.expect_value(t, test_download_status(&download).download_state, Offline_Region_Download_State.Inactive)
	}

	// A download interrupted and resumed counts each resource once.
	@(test)
	offline__tests__offline_download__an_interrupted_download_resumes_and_counts_each_resource_once :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		Captured :: struct {
			t:           ^testing.T,
			interrupted: bool, // Cell: single-thread.
			run_loop:    Test_Loop, // Owned.
			later:       Later_Download, // Owned.
			stop_queue:  Database_Queue, // Owned.
		}
		Interrupt :: struct {
			stop:  Database_Queue, // Owned.
			later: Later_Download, // Owned.
		}
		test := offline_test_make()
		defer offline_test_destroy(&test)
		region := created_region(t, &test)
		defer offline_region_destroy(&region)
		download := offline_test_download(&test, region.id, STYLE_URL, true)
		defer test_download_destroy(&download)
		respond_to_full_style(t, &test)

		test_download_set_observer(
			&download,
			observer_create(
				Observer {
					status_changed_fn = support.closure_create(
						Captured {
							t = t,
							run_loop = test_loop_clone(&test.run_loop),
							later = test_download_downgrade(&download),
							stop_queue = queue_clone(&test.queue),
						},
						proc(env: rawptr, status: Offline_Region_Status) {
							captured := (^Captured)(env)
							status := status
							if !captured.interrupted && status.completed_resource_count > 0 {
								captured.interrupted = true
								testing.expect(captured.t, !offline_region_status_complete(&status))
								test_loop_schedule(
									&captured.run_loop,
									support.job_make(
										Interrupt {
											queue_clone(&captured.stop_queue),
											later_download_clone(&captured.later),
										},
										proc(interrupt: ^Interrupt) {
											later_download_set_state(&interrupt.later, .Inactive)
											queue_stop(&interrupt.stop)
										},
										proc(interrupt: ^Interrupt) {
											queue_destroy(&interrupt.stop)
											later_download_destroy(&interrupt.later)
										},
									),
								)
							}
						},
						proc(captured: ^Captured) {
							test_loop_destroy(&captured.run_loop)
							later_download_destroy(&captured.later)
							queue_destroy(&captured.stop_queue)
						},
					),
				},
			),
		)
		test_download_set_state(&download, .Active)
		test_loop_run(&test.run_loop)

		status := run_until_inactive(t, &test, &download, nil)
		testing.expect(t, offline_region_status_complete(&status))
		testing.expect_value(t, status.required_tile_count, status.completed_tile_count)
		testing.expect_value(t, status.completed_resource_count, 256 + 8)
	}

	// An error that the network doesn't retry skips its resource: the region
	// completes without it, and no longer counts it as required.
	a_resource_that_fails_for_good_is_reported_and_the_download_completes :: proc(
		t: ^testing.T,
		kind: Kind,
		reason: Reason,
	) {
		test := offline_test_make()
		defer offline_test_destroy(&test)
		region := created_region(t, &test)
		defer offline_region_destroy(&region)
		download := offline_test_download(&test, region.id, STYLE_URL, true)
		defer test_download_destroy(&download)
		respond_to_full_style(t, &test)
		offline_test_respond(&test, kind, answer_clones(response_error(resource_error_make(reason, ""))))

		errors := collect_errors()
		defer support.arc_release(errors)
		status := run_until_inactive(t, &test, &download, support.arc_clone(errors))
		testing.expect(t, offline_region_status_complete(&status))
		testing.expect_value(t, status.completed_resource_count, status.required_resource_count)
		testing.expect_value(t, status.completed_tile_count, status.required_tile_count)
		testing.expect(t, len(errors.value) > 0)
		for error in errors.value {
			testing.expect_value(t, error.reason, reason)
		}
	}

	@(test)
	offline__tests__offline_download__a_resource_that_fails_for_good_is_reported_and_the_download_completes__case_1_a_sprite_not_found :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_resource_that_fails_for_good_is_reported_and_the_download_completes(t, .Sprite_JSON, .Not_Found)
	}

	@(test)
	offline__tests__offline_download__a_resource_that_fails_for_good_is_reported_and_the_download_completes__case_2_a_sprite_forbidden :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_resource_that_fails_for_good_is_reported_and_the_download_completes(t, .Sprite_JSON, .Other)
	}

	@(test)
	offline__tests__offline_download__a_resource_that_fails_for_good_is_reported_and_the_download_completes__case_3_a_tile_forbidden :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		a_resource_that_fails_for_good_is_reported_and_the_download_completes(t, .Tile, .Other)
	}

	// `data` with an ETag and a modification date. Copies `data` and `etag`.
	validated_response :: proc(data, etag: string, modified: Timestamp) -> Response {
		response := with_data(data)
		response.etag = strings.clone(etag, response.allocator)
		response.modified = modified
		return response
	}

	// What answers the requests of `a_download_refreshes_an_invalidated_region`
	// after the invalidation.
	Revalidate :: struct {
		t:            ^testing.T,
		requested:    ^Shared_Cell([dynamic]Kind), // Strong.
		kind:         Kind,
		prior_etag:   string,
		not_modified: bool,
		data:         string, // Borrowed: valid during the test.
		etag:         string,
		modified:     Timestamp,
		expires:      Timestamp,
	}

	revalidate :: proc(captured: Revalidate) -> Answer_Fn {
		return support.closure_create(captured, proc(env: rawptr, resource: ^Resource) -> Response {
			captured := (^Revalidate)(env)
			append(&captured.requested.value, captured.kind)
			if prior, ok := &resource.prior.?; testing.expect(captured.t, ok, "a prior copy") {
				testing.expect_value(captured.t, prior.etag, Maybe(string)(captured.prior_etag))
				testing.expect_value(captured.t, prior.modified, Maybe(Timestamp)(captured.modified))
			}
			result :=
				response_not_modified() if captured.not_modified else validated_response(captured.data, captured.etag, captured.modified)
			result.caching.expires = captured.expires
			return result
		}, proc(env: ^Revalidate) {
			support.arc_release(env.requested)
		})
	}

	// A download of an invalidated region revalidates each resource with its
	// validators, and keeps the copy the server says is not modified or takes
	// the new one.
	@(test)
	offline__tests__offline_download__a_download_refreshes_an_invalidated_region :: proc(t: ^testing.T) {
		testkit.begin(t)
		for not_modified in ([2][2]bool{{true, false}, {false, true}}) {
			style_not_modified, tile_not_modified := not_modified[0], not_modified[1]
			test := offline_test_make()
			defer offline_test_destroy(&test)
			region := created_region(t, &test)
			defer offline_region_destroy(&region)
			modified := hours_from_now(-1)
			expires := hours_from_now(1)

			old_style := read_fixture("inline_source.style.json")
			defer delete(old_style)
			new_style := slice.clone_to_dynamic(old_style[:])
			defer delete(new_style)
			append(&new_style, "\n")
			old_tile := read_fixture("0-0-0.vector.pbf")
			defer delete(old_tile)
			new_tile := "new tile"

			offline_test_respond(
				&test,
				.Style,
				answer_clones(validated_response(string(old_style[:]), "style-1", modified)),
			)
			offline_test_respond(
				&test,
				.Tile,
				answer_clones(validated_response(string(old_tile[:]), "tile-1", modified)),
			)
			download_until_inactive(t, &test, region.id, world_at_zoom(0.0), nil)

			invalidate_region(t, &test, region.id)

			requests := shared_cell(make([dynamic]Kind), proc(list: ^[dynamic]Kind) {delete(list^)})
			defer support.arc_release(requests)
			offline_test_respond(
				&test,
				.Style,
				revalidate(
					{
						t,
						support.arc_clone(requests),
						.Style,
						"style-1",
						style_not_modified,
						string(new_style[:]),
						"style-2",
						modified,
						expires,
					},
				),
			)
			offline_test_respond(
				&test,
				.Tile,
				revalidate(
					{
						t,
						support.arc_clone(requests),
						.Tile,
						"tile-1",
						tile_not_modified,
						new_tile,
						"tile-2",
						modified,
						expires,
					},
				),
			)
			status := download_until_inactive(t, &test, region.id, world_at_zoom(0.0), nil)
			testing.expectf(t, slice.equal(requests.value[:], []Kind{.Style, .Tile}), "%v", requests.value)

			style_ := string(old_style[:]) if style_not_modified else string(new_style[:])
			tile := string(old_tile[:]) if tile_not_modified else new_tile
			testing.expect_value(t, status.completed_resource_count, 2)
			testing.expect_value(t, status.completed_tile_count, 1)
			testing.expect_value(
				t,
				status.completed_resource_size,
				stored_size(transmute([]u8)style_) + stored_size(transmute([]u8)tile),
			)
			testing.expect_value(t, status.completed_tile_size, stored_size(transmute([]u8)tile))

			check_stored :: proc(
				t: ^testing.T,
				test: ^Offline_Test,
				resource: Resource,
				data, etag: string,
				expires: Timestamp,
				loc := #caller_location,
			) {
				stored := get_stored(t, test, resource, loc)
				defer response_destroy(&stored)
				testing.expect_value(t, stored.caching, Caching{expires = expires, must_revalidate = false}, loc)
				testing.expect(t, data_of(t, &stored, loc) == data, loc = loc)
				testing.expect_value(t, stored.etag, Maybe(string)(etag), loc)
			}
			check_stored(
				t,
				&test,
				resource_style(STYLE_URL),
				style_,
				"style-1" if style_not_modified else "style-2",
				expires,
			)
			check_stored(
				t,
				&test,
				xyz_tile(TILES, 0, 0, 0),
				tile,
				"tile-1" if tile_not_modified else "tile-2",
				expires,
			)
		}
	}

	// A download keeps the fresh resources that the region holds, and
	// revalidates the stale ones.
	@(test)
	offline__tests__offline_download__a_download_revalidates_only_stale_stored_resources :: proc(t: ^testing.T) {
		testkit.begin(t)
		Requested :: struct {
			url:  string, // Owned.
			etag: Maybe(string), // Owned.
		}
		Requests :: Shared_Cell([dynamic]Requested)
		Captured :: struct {
			requests: ^Requests, // Strong.
			future:   Timestamp,
		}
		test := offline_test_make()
		defer offline_test_destroy(&test)
		region := created_region(t, &test)
		defer offline_region_destroy(&region)
		past := hours_from_now(-1)
		future := hours_from_now(1)

		// The style and the z0 tile have expired; the z1 tiles are fresh.
		style_ := offline_test_response(&test, "inline_source.style.json")
		style_.etag = strings.clone("style-1", style_.allocator)
		style_.caching = Caching {
			expires         = past,
			must_revalidate = true,
		}
		put(&test, resource_style(STYLE_URL), style_)
		expired_tile := offline_test_response(&test, "0-0-0.vector.pbf")
		expired_tile.etag = strings.clone("tile-1", expired_tile.allocator)
		expired_tile.caching.expires = past
		put(&test, xyz_tile(TILES, 0, 0, 0), expired_tile)
		for at in ([4][2]u32{{0, 0}, {0, 1}, {1, 0}, {1, 1}}) {
			fresh_tile := offline_test_response(&test, "0-0-0.vector.pbf")
			fresh_tile.caching = Caching {
				expires         = future,
				must_revalidate = true,
			}
			put(&test, xyz_tile(TILES, at.x, at.y, 1), fresh_tile)
		}

		requests := shared_cell(make([dynamic]Requested), proc(requests: ^[dynamic]Requested) {
			for request in requests {
				delete(request.url)
				delete(request.etag.? or_else "")
			}
			delete(requests^)
		})
		defer support.arc_release(requests)
		for kind in ([2]Kind{.Style, .Tile}) {
			offline_test_respond(
				&test,
				kind,
				support.closure_create(
					Captured{support.arc_clone(requests), future},
					proc(env: rawptr, resource: ^Resource) -> Response {
						captured := (^Captured)(env)
						requested := Requested {
							url = strings.clone(resource.url),
						}
						if prior, ok := resource.prior.?; ok {
							if etag, tagged := prior.etag.?; tagged {
								requested.etag = strings.clone(etag)
							}
						}
						append(&captured.requests.value, requested)
						response := response_not_modified()
						response.caching.expires = captured.future
						return response
					},
					proc(env: ^Captured) {
						support.arc_release(env.requests)
					},
				),
			)
		}

		status := download_until_inactive(t, &test, region.id, world_at_zoom(1.0), nil)

		expected := []Requested{{STYLE_URL, "style-1"}, {"http://127.0.0.1:3000/0-0-0.vector.pbf", "tile-1"}}
		testing.expectf(t, slice.equal(requests.value[:], expected), "%v, not %v", requests.value, expected)
		testing.expect_value(t, status.completed_resource_count, 6)
		testing.expect_value(t, status.completed_tile_count, 5)
		testing.expect_value(t, status.completed_resource_size, test.size.value)
		refreshed := get_stored(t, &test, xyz_tile(TILES, 0, 0, 0))
		defer response_destroy(&refreshed)
		testing.expect_value(t, refreshed.caching.expires, Maybe(Timestamp)(future))
		testing.expect_value(t, refreshed.etag, Maybe(string)("tile-1"))
	}

	// In temp memory.
	tile_text :: proc(url_template: string) -> string {
		return fmt.tprintf("tile %s", url_template)
	}

	// A refresh whose style moved a tile counts the current style's tiles
	// while it runs, and keeps the earlier tile, stale, in the region.
	@(test)
	offline__tests__offline_download__a_refresh_keeps_tiles_that_only_an_earlier_style_listed :: proc(t: ^testing.T) {
		testkit.begin(t)
		test := offline_test_make()
		defer offline_test_destroy(&test)
		region := created_region(t, &test)
		defer offline_region_destroy(&region)
		v1 := "http://127.0.0.1:3000/v1/{z}-{x}-{y}.pbf"
		v2 := "http://127.0.0.1:3000/v2/{z}-{x}-{y}.pbf"
		tile_url := shared_cell(v1)
		defer support.arc_release(tile_url)
		offline_test_respond(
			&test,
			.Style,
			support.closure_create(support.arc_clone(tile_url), proc(env: rawptr, _: ^Resource) -> Response {
					return with_data(inline_source_style((^^Shared_Cell(string))(env)^.value))
				}, proc(env: ^^Shared_Cell(string)) {
					support.arc_release(env^)
				}),
		)
		offline_test_respond(&test, .Tile, {
			call = proc(env: rawptr, resource: ^Resource) -> Response {
				tile_data := &resource.tile_data.?
				return with_data(tile_text(tile_data.url_template))
			},
		})
		download_until_inactive(t, &test, region.id, world_at_zoom(0.0), nil)

		tile_url.value = v2
		invalidate_region(t, &test, region.id)
		download := offline_test_add_download(&test, region.id, world_at_zoom(0.0), face(test.file_source))
		defer test_download_destroy(&download)
		active := run_until_inactive(t, &test, &download, nil)

		v1_size := stored_size(transmute([]u8)tile_text(v1))
		v2_size := stored_size(transmute([]u8)tile_text(v2))
		testing.expect(t, offline_region_status_complete(&active))
		testing.expect_value(t, active.completed_resource_count, 2)
		testing.expect_value(t, active.completed_tile_count, 1)
		testing.expect_value(t, active.completed_tile_size, v2_size)

		// Once it stops, the status counts the earlier tile as well.
		stored := test_download_status(&download)
		testing.expect(t, offline_region_status_complete(&stored))
		testing.expect_value(t, stored.required_resource_count, 2)
		testing.expect_value(t, stored.required_tile_count, 1)
		testing.expect_value(t, stored.completed_resource_count, 3)
		testing.expect_value(t, stored.completed_tile_count, 2)
		testing.expect_value(t, stored.completed_tile_size, v1_size + v2_size)

		earlier := get_stored(t, &test, xyz_tile(v1, 0, 0, 0))
		defer response_destroy(&earlier)
		testing.expect(t, !caching_is_fresh(&earlier.caching, now()) && caching_is_usable(&earlier.caching, now()))
		current := get_stored(t, &test, xyz_tile(v2, 0, 0, 0))
		defer response_destroy(&current)
		testing.expect_value(t, data_of(t, &current), tile_text(v2))
	}

	expect_reasons :: proc(
		t: ^testing.T,
		errors: ^Shared_Errors,
		expected: []Reason,
		case_: string,
		loc := #caller_location,
	) {
		reasons := make([dynamic]Reason)
		defer delete(reasons)
		for error in errors.value {
			append(&reasons, error.reason)
		}
		testing.expectf(t, slice.equal(reasons[:], expected), "%s: %v, not %v", case_, reasons, expected, loc = loc)
	}

	// A style or TileJSON that names no tiles, or that can't be read, leaves a
	// region of what loaded, reports the failure, and says whether the count
	// of required resources is precise.
	@(test)
	offline__tests__offline_download__a_style_without_tiles_or_unreadable_leaves_what_loaded :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			label:           string,
			style:           Response, // Owned.
			source:          Maybe(Response), // Owned.
			errors:          []Reason,
			resources:       u64,
			precise:         bool,
			// Whether the database, with no download running, finds the
			// region complete and its count precise: it can't, without the
			// TileJSON.
			stored_complete: bool,
		}
		cases := [4]Case {
			{
				label = "an inline source without tile URLs",
				style = with_data(`{"version":8,"sources":{"inline":{"type":"vector","tiles":[]}},"layers":[]}`),
				source = nil,
				errors = {},
				resources = 1,
				precise = true,
				stored_complete = true,
			},
			{
				label = "a TileJSON without tile URLs",
				style = with_data(TILE_JSON_SOURCE_STYLE),
				source = with_data(`{"tilejson":"2.1.0","tiles":[]}`),
				errors = {.Other},
				resources = 2,
				precise = false,
				stored_complete = true,
			},
			{
				label = "a TileJSON that isn't found",
				style = with_data(TILE_JSON_SOURCE_STYLE),
				source = not_found(),
				errors = {.Not_Found},
				resources = 1,
				precise = true,
				stored_complete = false,
			},
			{
				label = "a style without content",
				style = no_content(),
				source = nil,
				errors = {.Other},
				resources = 1,
				precise = false,
				stored_complete = true,
			},
		}
		for case_ in cases {
			test := offline_test_make()
			defer offline_test_destroy(&test)
			region := created_region(t, &test)
			defer offline_region_destroy(&region)
			offline_test_respond(&test, .Style, answer_clones(case_.style))
			if source, ok := case_.source.?; ok {
				offline_test_respond(&test, .Source, answer_clones(source))
			}
			errors := collect_errors()
			defer support.arc_release(errors)
			status := download_until_inactive(t, &test, region.id, world_at_zoom(0.0), support.arc_clone(errors))
			expect_reasons(t, errors, case_.errors, case_.label)
			testing.expectf(
				t,
				status.required_resource_count == case_.resources &&
				status.completed_resource_count == case_.resources &&
				status.required_tile_count == 0 &&
				status.required_resource_count_is_precise == case_.precise,
				"%s: %v",
				case_.label,
				status,
			)

			stored := stored_status(&test, region.id)
			testing.expectf(
				t,
				offline_region_status_complete(&stored) == case_.stored_complete,
				"%s: %v",
				case_.label,
				stored,
			)
			if case_.stored_complete {
				testing.expectf(
					t,
					stored.required_resource_count == case_.resources &&
					stored.required_tile_count == 0 &&
					stored.required_resource_count_is_precise == case_.precise,
					"%s: %v",
					case_.label,
					stored,
				)
			} else {
				testing.expectf(t, !stored.required_resource_count_is_precise, "%s", case_.label)
			}
		}
	}

	// Downloads a region of a style, a TileJSON, and one tile, then invalidates
	// it. The style and the TileJSON have the bodies the case sets. Free it with
	// `refreshed_region_destroy`.
	Refreshed_Region :: struct {
		test:          Offline_Test, // Owned.
		region:        Offline_Region, // Owned.
		style:         ^Shared_Response, // Strong.
		source:        ^Shared_Response, // Strong.
		tile_requests: ^Shared_Cell(i32), // Strong.
		downloaded:    Offline_Region_Status,
	}

	REFRESHED_TILE_URL :: "http://127.0.0.1:3000/{z}-{x}-{y}.pbf"

	refreshed_region_make :: proc(t: ^testing.T) -> Refreshed_Region {
		test := offline_test_make()
		region := created_region(t, &test)
		style_ := shared_cell(with_data(TILE_JSON_SOURCE_STYLE), response_destroy)
		source := shared_cell(with_data(tile_json(REFRESHED_TILE_URL)), response_destroy)
		tile_requests := shared_cell(i32(0))
		offline_test_respond(&test, .Style, answer_current(support.arc_clone(style_)))
		offline_test_respond(&test, .Source, answer_current(support.arc_clone(source)))
		offline_test_respond(
			&test,
			.Tile,
			support.closure_create(support.arc_clone(tile_requests), proc(env: rawptr, _: ^Resource) -> Response {
					(^^Shared_Cell(i32))(env)^.value += 1
					return with_data("tile")
				}, proc(env: ^^Shared_Cell(i32)) {
					support.arc_release(env^)
				}),
		)
		downloaded := download_until_inactive(t, &test, region.id, world_at_zoom(0.0), nil)
		invalidate_region(t, &test, region.id)
		return {test, region, style_, source, tile_requests, downloaded}
	}

	refreshed_region_destroy :: proc(self: ^Refreshed_Region) {
		offline_test_destroy(&self.test)
		offline_region_destroy(&self.region)
		support.arc_release(self.style)
		support.arc_release(self.source)
		support.arc_release(self.tile_requests)
		self^ = {}
	}

	// A refresh whose new style or TileJSON fails goes on from the stored
	// copy: it reports the failure, keeps every resource, and refreshes the
	// tiles.
	@(test)
	offline__tests__offline_download__a_refresh_goes_on_from_the_stored_style_or_tilejson :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			label:    string,
			of_style: bool,
			response: proc() -> Response,
			reason:   Reason,
		}
		not_json :: proc() -> Response {
			return with_data("not JSON")
		}
		no_tiles :: proc() -> Response {
			return with_data(`{"tilejson":"2.1.0","tiles":[]}`)
		}
		cases := [7]Case {
			{"a style that isn't found", true, not_found, .Not_Found},
			{"a TileJSON that isn't found", false, not_found, .Not_Found},
			{"an invalid style", true, not_json, .Other},
			{"an invalid TileJSON", false, not_json, .Other},
			{"a style without content", true, no_content, .Other},
			{"a TileJSON without content", false, no_content, .Other},
			{"a TileJSON without tile URLs", false, no_tiles, .Other},
		}
		for case_ in cases {
			refreshed := refreshed_region_make(t)
			defer refreshed_region_destroy(&refreshed)
			shared_response_set(refreshed.style if case_.of_style else refreshed.source, case_.response())

			errors := collect_errors()
			defer support.arc_release(errors)
			test := &refreshed.test
			status := download_until_inactive(
				t,
				test,
				refreshed.region.id,
				world_at_zoom(0.0),
				support.arc_clone(errors),
			)
			expect_reasons(t, errors, {case_.reason}, case_.label)
			testing.expectf(t, status.required_resource_count_is_precise, "%s", case_.label)
			downloaded := &refreshed.downloaded
			testing.expectf(
				t,
				status.completed_resource_count == downloaded.completed_resource_count &&
				status.completed_resource_size == downloaded.completed_resource_size &&
				status.completed_tile_count == downloaded.completed_tile_count,
				"%s: %v, not %v",
				case_.label,
				status,
				downloaded^,
			)
			tile_requests := refreshed.tile_requests.value
			testing.expectf(t, tile_requests == 2, "%s: %d", case_.label, tile_requests)
			tile := get_stored(t, test, xyz_tile(REFRESHED_TILE_URL, 0, 0, 0))
			defer response_destroy(&tile)
			testing.expectf(t, !tile.caching.must_revalidate, "%s", case_.label)
			style_ := get_stored(t, test, resource_style(STYLE_URL))
			defer response_destroy(&style_)
			data := data_of(t, &style_)
			testing.expectf(t, data == TILE_JSON_SOURCE_STYLE, "%s: %s", case_.label, data)
		}
	}

	@(test)
	offline__tests__offline_download__pausing_from_an_error_stops_the_refresh :: proc(t: ^testing.T) {
		testkit.begin(t)
		Captured :: struct {
			later: Later_Download, // Owned.
			stop:  Test_Loop, // Owned.
		}
		refreshed := refreshed_region_make(t)
		defer refreshed_region_destroy(&refreshed)
		test := &refreshed.test
		shared_response_set(refreshed.style, with_data("not JSON"))

		// The observer pauses the download when it reports the invalid style.
		// One request at a time, so that work the pause failed to stop would
		// still be queued when the download resumes.
		download := offline_test_add_download(test, refreshed.region.id, world_at_zoom(0.0), face(test.file_source))
		defer test_download_destroy(&download)
		test_download_set_maximum_concurrent_requests(&download, 1)
		test_download_set_observer(
			&download,
			observer_create(
				Observer {
					response_error_fn = support.closure_create(
						Captured{test_download_downgrade(&download), test_loop_clone(&test.run_loop)},
						proc(env: rawptr, _: Resource_Error) {
							captured := (^Captured)(env)
							later_download_set_state(&captured.later, .Inactive)
							test_loop_stop(&captured.stop)
						},
						proc(captured: ^Captured) {
							later_download_destroy(&captured.later)
							test_loop_destroy(&captured.stop)
						},
					),
				},
			),
		)
		test_download_set_state(&download, .Active)
		test_loop_run(&test.run_loop)
		testing.expect_value(t, refreshed.tile_requests.value, 1)

		// Resumed with a valid style, the refresh counts each resource once.
		shared_response_set(refreshed.style, with_data(TILE_JSON_SOURCE_STYLE))
		completed := run_until_inactive(t, test, &download, nil)
		stored := test_download_status(&download)
		testing.expect_value(t, completed.completed_resource_count, 3)
		testing.expect_value(t, completed.completed_tile_count, 1)
		testing.expect_value(t, stored.completed_resource_count, completed.completed_resource_count)
		testing.expect_value(t, stored.completed_resource_size, completed.completed_resource_size)
		testing.expect_value(t, refreshed.tile_requests.value, 2)
	}

	No_Instance :: struct {
		dynamic_layer_instance: Dynamic_Layer_Instance,
		allocator:              runtime.Allocator, // the box's allocator
	}

	@(rodata)
	no_instance_vtable := Dynamic_Layer_Instance_VTable {
		destroy = proc(self: ^Dynamic_Layer_Instance) {
			instance := container_of(self, No_Instance, "dynamic_layer_instance")
			free(instance, instance.allocator)
		},
	}

	Models :: struct {
		using arc:             support.Arc,
		dynamic_layer_handler: Dynamic_Layer_Handler,
	}

	@(rodata)
	models_vtable := Dynamic_Layer_Handler_VTable {
		create_instance = proc(
			self: ^Dynamic_Layer_Handler,
			_: ^Dynamic_Layer_Values,
			allocator: runtime.Allocator,
		) -> ^Dynamic_Layer_Instance {
			instance := new(No_Instance, allocator)
			instance^ = {
				dynamic_layer_instance = {vtable = &no_instance_vtable},
				allocator = allocator,
			}
			return &instance.dynamic_layer_instance
		},
	}

	models_create :: proc() -> ^Dynamic_Layer_Handler {
		self := support.arc_create(Models{})
		self.dynamic_layer_handler = {
			owner  = &self.arc,
			vtable = &models_vtable,
		}
		return &self.dynamic_layer_handler
	}

	// A download fetches the files that plugin layers' resource properties name
	// in the style alone: their constants and their expressions' literal
	// outputs, other than local files, inline `data:` URIs, and URLs from tile
	// data.
	@(test)
	offline__tests__offline_download__a_download_fetches_the_files_plugin_layers_name_in_the_style :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		Captured :: struct {
			t:       ^testing.T,
			fetched: ^Shared_Strings, // Strong.
			size:    ^Shared_Cell(u64), // Strong.
		}
		resource :: proc(
			name: string,
			scope: mln_style.Property_Scope,
			data_driven: bool,
			default: string,
		) -> mln_style.Dynamic_Property_Desc {
			return {
				name = strings.clone(name),
				scope = scope,
				data_driven = data_driven,
				default = strings.clone(default),
				attribute = nil,
				paint_lays_out = false,
				resource = mln_style.Resource_Spec{usage = {.Draw}, kind = 0},
				transitions = false,
			}
		}
		style_type, style_type_err := mln_style.dynamic_style_layer_type_create(
			{
				info = mln_style.Layer_Type_Info{name = "test:offline-models", source = .Geometry, from_json = true},
				properties = slice.clone_to_dynamic(
					[]mln_style.Dynamic_Property_Desc {
						resource("model", .Layout, true, "https://example.com/fallback.glb"),
						resource("icon", .Paint, false, ""),
					},
				),
				reports_content_elevation = false,
			},
		)
		if style_type_err != nil {
			testing.fail_now(t, "DynamicStyleLayerType::new failed")
		}
		layer_type := dynamic_layer_type_create(Dynamic_Layer_Config{style = style_type}, models_create())
		builder := registry_builder()
		testing.expect(t, registry_builder_add_dynamic_layer_type(&builder, layer_type) == nil)
		registry_ := registry_builder_build(builder)
		builder = {}

		test := offline_test_make()
		defer offline_test_destroy(&test)
		region := created_region(t, &test)
		defer offline_region_destroy(&region)
		offline_test_respond(
			&test,
			.Style,
			answer_clones(
				with_data(
					`{"version": 8, "sources": {},
            "layers": [
                {"id": "kinds", "type": "test:offline-models", "source": "s", "source-layer": "cars",
                 "layout": {"model": ["match", ["get", "kind"],
                     "car", "https://example.com/car.glb",
                     "truck", "asset://truck.glb",
                     "local", "FILE:///tmp/local.glb",
                     "inline", "data:application/octet-stream;base64,AA==",
                     ""]},
                 "paint": {"icon": "https://example.com/icon.glb"}},
                {"id": "per-feature", "type": "test:offline-models", "source": "s", "source-layer": "cars",
                 "layout": {"model": ["get", "model"]}},
                {"id": "case-boolean", "type": "test:offline-models", "source": "s", "source-layer": "cars",
                 "layout": {"model": ["case", ["boolean", ["get", "alternate"]],
                     "https://example.com/alt.glb",
                     "https://example.com/car.glb"]}}
            ]}`,
				),
			),
		)
		files := shared_cell(make([dynamic]string), strings_destroy)
		defer support.arc_release(files)
		offline_test_respond(
			&test,
			.Plugin,
			support.closure_create(
				Captured{t, support.arc_clone(files), support.arc_clone(test.size)},
				proc(env: rawptr, resource: ^Resource) -> Response {
					captured := (^Captured)(env)
					assert_offline(captured.t, resource)
					append(&captured.fetched.value, strings.clone(resource.url))
					return fixture_response(captured.size, "radar.gif")
				},
				proc(captured: ^Captured) {
					support.arc_release(captured.fetched)
					support.arc_release(captured.size)
				},
			),
		)
		download := add_download_with(
			&test,
			region.id,
			pyramid(STYLE_URL, mln_style.LAT_LNG_BOUNDS_WORLD, 0.0, 0.0, false),
			face(test.file_source),
			registry_,
		)
		defer test_download_destroy(&download)

		status := run_until_inactive(t, &test, &download, nil)
		slice.sort(files.value[:])
		expected := []string {
			"https://example.com/alt.glb",
			"https://example.com/car.glb",
			"https://example.com/fallback.glb",
			"https://example.com/icon.glb",
		}
		testing.expectf(t, slice.equal(files.value[:], expected), "%v, not %v", files.value, expected)
		testing.expect(t, offline_region_status_complete(&status) && status.required_resource_count_is_precise)
		// The style and the four files (including the default URL for expression
		// fallbacks).
		testing.expect_value(t, status.completed_resource_count, 5)
	}

	a_download_counts_a_font_file_once :: proc(t: ^testing.T, glyphs: bool) {
		test := offline_test_make()
		defer offline_test_destroy(&test)
		region := created_region(t, &test)
		defer offline_region_destroy(&region)
		STYLE_START :: `{"version": 8,`
		GLYPHS :: `"glyphs": "https://example.com/{fontstack}/{range}.pbf",`
		STYLE_END :: `"font-faces": {
                "Test": "https://example.com/font.ttf",
                "Alias": "https://example.com/font.ttf",
                "Local": "asset://local.ttf"
            },
            "sources": {},
            "layers": [{"id":"labels", "type":"symbol", "source":"s", "layout":{"text-font":["Test"],"text-field":"a"}}]
        }`
		offline_test_respond(
			&test,
			.Style,
			answer_clones(with_data(STYLE_START + GLYPHS + STYLE_END if glyphs else STYLE_START + STYLE_END)),
		)
		offline_test_respond(&test, .Glyphs, answer_clones(with_data("font")))
		download := offline_test_download(&test, region.id, STYLE_URL, true)
		defer test_download_destroy(&download)
		active := run_until_inactive(t, &test, &download, nil)
		stored := test_download_status(&download)
		// The style and one font file, plus the stack's glyph ranges.
		expected := u64(258) if glyphs else 2
		testing.expect_value(t, active.required_resource_count, expected)
		testing.expect_value(t, stored.required_resource_count, expected)
		testing.expect_value(t, stored.completed_resource_count, expected)
	}

	@(test)
	offline__tests__offline_download__a_download_counts_a_font_file_once__case_1_glyphs :: proc(t: ^testing.T) {
		testkit.begin(t)
		a_download_counts_a_font_file_once(t, true)
	}

	@(test)
	offline__tests__offline_download__a_download_counts_a_font_file_once__case_2_faces_only :: proc(t: ^testing.T) {
		testkit.begin(t)
		a_download_counts_a_font_file_once(t, false)
	}

	// How a download with a request in flight ends.
	Ending :: enum {
		Pause,
		Remove,
		Clear,
		Replace,
	}

	// Whatever ends a download cancels its request in flight, and all but a
	// pause release its observer.
	@(test)
	port__offline__offline_download__an_ended_download_cancels_its_requests :: proc(t: ^testing.T) {
		testkit.begin(t)
		for ending in Ending {
			test := offline_test_make()
			defer offline_test_destroy(&test)
			network := stub_file_source_create(.Manual)
			defer support.arc_release(network)
			region := created_region(t, &test)
			defer offline_region_destroy(&region)
			download := offline_test_download_with_zoom(&test, region.id, STYLE_URL, 0.0, 0.0, true, face(network))
			defer test_download_destroy(&download)
			held := shared_cell(0)
			defer support.arc_release(held)
			test_download_set_observer(
				&download,
				observer_create(
					Observer {
						status_changed_fn = support.closure_create(
							support.arc_clone(held),
							proc(env: rawptr, _: Offline_Region_Status) {
								(^^Shared_Cell(int))(env)^.value += 1
							},
							proc(env: ^^Shared_Cell(int)) {
								support.arc_release(env^)
							},
						),
					},
				),
			)
			test_download_set_state(&download, .Active)
			test_loop_run_once(&test.run_loop)
			style := take_style(t, network)
			defer responder_destroy(&style)
			testing.expectf(t, !responder_is_cancelled(&style), "%v", ending)

			downloads := &test.worker.value.downloads.?
			switch ending {
			case .Pause:
				test_download_set_state(&download, .Inactive)
			case .Remove:
				removed, ok := downloads_remove(downloads, region.id)
				testing.expect(t, ok)
				offline_download_destroy(&removed)
			case .Clear:
				downloads_clear(downloads)
			case .Replace:
				again := offline_test_download(&test, region.id, STYLE_URL, true)
				test_download_destroy(&again)
			}
			testing.expectf(t, responder_is_cancelled(&style), "%v", ending)
			references := support.arc_strong_count(held)
			testing.expectf(t, references == (2 if ending == .Pause else 1), "%v: %d", ending, references)
		}
	}

	// The oldest held request of `url` in `source`, for the test to answer. The
	// caller owns the responder.
	take_url :: proc(
		t: ^testing.T,
		source: ^Stub_File_Source,
		url: string,
		loc := #caller_location,
	) -> (
		responder: Responder,
	) {
		resource, taken, ok := stub_file_source_take_first(source, proc(resource: ^Resource, url: string) -> bool {
				return resource.url == url
			}, url)
		resource_destroy(&resource)
		if !ok {
			testing.fail_now(t, url, loc)
		}
		return taken
	}

	// Answers the held request of `url` with `response`, which it takes over,
	// and runs what that sets off.
	answer_url :: proc(
		t: ^testing.T,
		test: ^Offline_Test,
		source: ^Stub_File_Source,
		url: string,
		response: Response,
		loc := #caller_location,
	) {
		responder := take_url(t, source, url, loc)
		defer responder_destroy(&responder)
		responder_send(&responder, response)
		test_loop_run_once(&test.run_loop)
	}

	// The status of a download that didn't run counts each kind of resource that
	// the stored style lists: the glyph ranges of each font stack, and the tiles
	// at the nearest zoom of a source that rounds it, at the zoom below of one
	// that doesn't.
	@(test)
	port__offline__offline_download__an_inactive_status_counts_each_font_stack_and_rounds_zooms :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		test := offline_test_make()
		defer offline_test_destroy(&test)
		region := created_region(t, &test)
		defer offline_region_destroy(&region)
		download := offline_test_download_with_zoom(
			&test,
			region.id,
			STYLE_URL,
			0.6,
			0.6,
			true,
			face(test.file_source),
		)
		defer test_download_destroy(&download)
		put_region_resource(
			&test,
			region.id,
			resource_style(STYLE_URL),
			with_data(
				`{"version": 8, "glyphs": "https://example.com/{fontstack}/{range}.pbf",
                "font-faces": {
                    "F": "https://example.com/f.ttf", "G": "DATA:font/ttf;base64,AA==", "H": "file:///h.ttf"
                },
                "sources": {
                    "vector": {"type": "vector", "maxzoom": 0, "tiles": ["https://example.com/{z}/{x}/{y}.pbf"]},
                    "raster": {"type": "raster", "tileSize": 512, "tiles": ["https://example.com/{z}/{x}/{y}.png"]}
                },
                "layers": [
                    {"id": "a", "type": "symbol", "source": "vector", "source-layer": "s",
                     "layout": {"text-font": ["A"], "text-field": "a"}},
                    {"id": "b", "type": "symbol", "source": "vector", "source-layer": "s",
                     "layout": {"text-font": ["B"], "text-field": "b"}}
                ]}`,
			),
		)
		status := test_download_status(&download)
		// Vector tile 0/0/0, and the four raster tiles of zoom 1.
		testing.expect_value(t, status.required_tile_count, 5)
		testing.expect_value(t, status.required_resource_count, 1 + 5 + 1 + 2 * u64(GLYPH_RANGES_PER_FONT_STACK))
		testing.expect(t, status.required_resource_count_is_precise)
	}

	// The status counts the files that plugin layers name, but for those that a
	// download has nothing to fetch of.
	@(test)
	port__offline__offline_download__an_inactive_status_counts_the_files_plugin_layers_name :: proc(t: ^testing.T) {
		testkit.begin(t)
		model := mln_style.Dynamic_Property_Desc {
			name = strings.clone("model"),
			scope = .Layout,
			default = strings.clone(""),
			resource = mln_style.Resource_Spec{usage = {.Draw}, kind = 0},
		}
		style_type, style_type_err := mln_style.dynamic_style_layer_type_create(
			{
				info = mln_style.Layer_Type_Info{name = "test:offline-files", source = .Geometry, from_json = true},
				properties = slice.clone_to_dynamic([]mln_style.Dynamic_Property_Desc{model}),
			},
		)
		testing.expect(t, style_type_err == nil)
		layer_type := dynamic_layer_type_create(Dynamic_Layer_Config{style = style_type}, models_create())
		builder := registry_builder()
		testing.expect(t, registry_builder_add_dynamic_layer_type(&builder, layer_type) == nil)
		registry_ := registry_builder_build(builder)
		builder = {}

		test := offline_test_make()
		defer offline_test_destroy(&test)
		region := created_region(t, &test)
		defer offline_region_destroy(&region)
		put_region_resource(
			&test,
			region.id,
			resource_style(STYLE_URL),
			with_data(
				`{"version": 8, "sources": {}, "layers": [
                {"id": "a", "type": "test:offline-files", "source": "s", "source-layer": "l",
                 "layout": {"model": "https://example.com/a.glb"}},
                {"id": "b", "type": "test:offline-files", "source": "s", "source-layer": "l",
                 "layout": {"model": "asset://b.glb"}},
                {"id": "c", "type": "test:offline-files", "source": "s", "source-layer": "l",
                 "layout": {"model": "https://example.com/c.glb"}}
            ]}`,
			),
		)
		download := add_download_with(
			&test,
			region.id,
			pyramid(STYLE_URL, mln_style.LAT_LNG_BOUNDS_WORLD, 0.0, 0.0, false),
			face(test.file_source),
			registry_,
		)
		defer test_download_destroy(&download)
		testing.expect_value(t, test_download_status(&download).required_resource_count, 3)
	}

	// A region's download needs the region, and a network.
	@(test)
	port__offline__offline_download__a_download_needs_its_region_and_a_network :: proc(t: ^testing.T) {
		testkit.begin(t)
		test := offline_test_make()
		defer offline_test_destroy(&test)
		region := created_region(t, &test)
		defer offline_region_destroy(&region)
		downloads := &test.worker.value.downloads.?
		db := offline_test_db(&test)
		absent, absent_err := downloads_download(downloads, db, region.id + 1)
		testing.expect(t, absent == nil)
		id, not_found := absent_err.(Database_Error_Region_Not_Found)
		testing.expect(t, not_found && i64(id) == region.id + 1)
		download, err := downloads_download(downloads, db, region.id)
		testing.expect(t, err == nil && download != nil)

		network := downloads.network
		downloads.network = nil
		defer downloads.network = network
		// The one made already is still there.
		again, again_err := downloads_download(downloads, db, region.id)
		testing.expect(t, again_err == nil && again == download)
		_, offline_err := downloads_download(downloads, db, region.id + 1)
		failed, is_failed := offline_err.(Database_Error_Failed)
		testing.expect(t, is_failed && string(failed) == "Network file source unavailable.")
	}

	// Without its database, a download that didn't run knows of nothing that
	// it needs, not even its style.
	@(test)
	port__offline__offline_download__an_inactive_status_without_the_database_is_empty :: proc(t: ^testing.T) {
		testkit.begin(t)
		dir := testkit.temp_dir(t)
		test := offline_test_with_path(support.path_join(dir, "cache.db", context.temp_allocator))
		defer offline_test_destroy(&test)
		region := created_region(t, &test)
		defer offline_region_destroy(&region)
		put_region_resource(&test, region.id, resource_style(STYLE_URL), with_data("not a style"))
		download := offline_test_download(&test, region.id, STYLE_URL, true)
		defer test_download_destroy(&download)
		status := test_download_status(&download)
		testing.expect_value(t, status.completed_resource_count, 1)
		testing.expect_value(t, status.required_resource_count, 1)

		missing := support.path_join(dir, "missing/cache.db", context.temp_allocator)
		offline_database_change_path(offline_test_db(&test), missing)
		testing.expect_value(t, test_download_status(&download), Offline_Region_Status{})
	}

	// A stored style that can't be read is reported, and the region completes
	// with it.
	@(test)
	port__offline__offline_download__an_unreadable_stored_style_is_reported :: proc(t: ^testing.T) {
		testkit.begin(t)
		test := offline_test_make()
		defer offline_test_destroy(&test)
		region := created_region(t, &test)
		defer offline_region_destroy(&region)
		put_region_resource(&test, region.id, resource_style(STYLE_URL), with_data("not a style"))
		download := offline_test_download(&test, region.id, STYLE_URL, true)
		defer test_download_destroy(&download)
		errors := collect_errors()
		defer support.arc_release(errors)
		status := run_until_inactive(t, &test, &download, support.arc_clone(errors))
		if testing.expect_value(t, len(errors.value), 1) {
			error := errors.value[0]
			testing.expect_value(t, error.reason, Reason.Other)
			testing.expect(t, strings.has_prefix(error.message, "Can't parse " + STYLE_URL + ": "), error.message)
		}
		testing.expect(t, offline_region_status_complete(&status))
		testing.expect_value(t, status.completed_resource_count, 1)
	}

	// What loads is stored 64 resources at a time while others are left to ask
	// for.
	@(test)
	port__offline__offline_download__resources_are_stored_in_batches :: proc(t: ^testing.T) {
		testkit.begin(t)
		Counts :: Shared_Cell([dynamic]u64)
		On_Status :: struct {
			counts: ^Counts, // Strong.
			stop:   Test_Loop, // Owned.
		}
		test := offline_test_make()
		defer offline_test_destroy(&test)
		region := created_region(t, &test)
		defer offline_region_destroy(&region)
		respond_to_full_style(t, &test)
		download := offline_test_download(&test, region.id, STYLE_URL, true)
		defer test_download_destroy(&download)
		counts := shared_cell(make([dynamic]u64), proc(list: ^[dynamic]u64) {delete(list^)})
		defer support.arc_release(counts)
		test_download_set_observer(
			&download,
			observer_create(
				Observer {
					status_changed_fn = support.closure_create(
						On_Status{support.arc_clone(counts), test_loop_clone(&test.run_loop)},
						proc(env: rawptr, status: Offline_Region_Status) {
							captured := (^On_Status)(env)
							if status.download_state == .Active {
								append(&captured.counts.value, status.completed_resource_count)
							} else {
								test_loop_stop(&captured.stop)
							}
						},
						proc(captured: ^On_Status) {
							support.arc_release(captured.counts)
							test_loop_destroy(&captured.stop)
						},
					),
				},
			),
		)
		test_download_set_state(&download, .Active)
		test_loop_run(&test.run_loop)
		for batch in ([3]u64{64, 128, 192}) {
			testing.expectf(t, slice.contains(counts.value[:], batch), "%d of %v", batch, counts.value)
		}
		testing.expect(t, !slice.contains(counts.value[:], 63))
	}

	// While a download is active, its status is what it found so far, whatever
	// the region holds, and it is precise once each TileJSON arrived. A pause
	// forgets those that didn't: another style's are enough then. An image
	// source without a URL requires nothing.
	@(test)
	port__offline__offline_download__a_count_is_precise_once_each_tilejson_arrived :: proc(t: ^testing.T) {
		testkit.begin(t)
		TILEJSON :: `{"tilejson": "2.2.0", "tiles": ["https://example.com/{z}/{x}/{y}.pbf"]}`
		test := offline_test_make()
		defer offline_test_destroy(&test)
		network := stub_file_source_create(.Manual)
		defer support.arc_release(network)
		region := created_region(t, &test)
		defer offline_region_destroy(&region)
		download := offline_test_download_with_zoom(&test, region.id, STYLE_URL, 0.0, 0.0, true, face(network))
		defer test_download_destroy(&download)

		test_download_set_state(&download, .Active)
		expected := Offline_Region_Status {
			download_state          = .Active,
			required_resource_count = 1,
		}
		testing.expect_value(t, test_download_status(&download), expected)
		test_loop_run_once(&test.run_loop)
		// Stored, but stale: a download that goes on asks for it again.
		style := with_data(
			`{"version": 8, "sources": {
                    "a": {"type": "vector", "url": "https://example.com/a.json"},
                    "b": {"type": "vector", "url": "https://example.com/b.json"},
                    "c": {"type": "image", "url": "", "coordinates": [[0, 1], [1, 1], [1, 0], [0, 0]]}
                }, "layers": []}`,
		)
		style.caching.expires = hours_from_now(-1)
		answer_url(t, &test, network, STYLE_URL, style)
		status := test_download_status(&download)
		testing.expect_value(t, status.required_resource_count, 3)
		testing.expect(t, !status.required_resource_count_is_precise)
		answer_url(t, &test, network, "https://example.com/a.json", with_data(TILEJSON))
		status = test_download_status(&download)
		testing.expect_value(t, status.required_tile_count, 1)
		testing.expect(t, !status.required_resource_count_is_precise, "b.json didn't arrive")

		test_download_set_state(&download, .Inactive)
		test_download_set_state(&download, .Active)
		test_loop_run_once(&test.run_loop)
		answer_url(
			t,
			&test,
			network,
			STYLE_URL,
			with_data(
				`{"version": 8, "sources": {"c": {"type": "vector", "url": "https://example.com/c.json"}}, "layers": []}`,
			),
		)
		testing.expect(t, !test_download_status(&download).required_resource_count_is_precise)
		answer_url(t, &test, network, "https://example.com/c.json", with_data(TILEJSON))
		testing.expect(t, test_download_status(&download).required_resource_count_is_precise, "c.json arrived")
		testing.expect_value(t, test_download_status(&download).required_resource_count, 3)
	}

	// A tile is requested by its source's scheme and in the format of its data.
	// A pause forgets the tiles left, so the download that goes on requests each
	// once.
	@(test)
	port__offline__offline_download__tiles_are_requested_as_their_source_says_and_once :: proc(t: ^testing.T) {
		testkit.begin(t)
		test := offline_test_make()
		defer offline_test_destroy(&test)
		network := stub_file_source_create(.Manual)
		defer support.arc_release(network)
		region := created_region(t, &test)
		defer offline_region_destroy(&region)
		STYLE :: `{"version": 8, "sources": {
            "mlt": {"type": "vector", "scheme": "tms", "encoding": "mlt", "maxzoom": 1,
                    "tiles": ["https://example.com/{z}/{x}/{y}.mlt"]},
            "mvt": {"type": "vector", "maxzoom": 0, "tiles": ["https://example.com/{z}/{x}/{y}.mvt"]},
            "image": {"type": "raster", "tileSize": 512, "tiles": ["https://example.com/{z}/{x}/{y}.png"]}
        }, "layers": []}`
		paused := offline_test_add_download(
			&test,
			region.id,
			// The north: the upper row of zoom 1.
			pyramid(STYLE_URL, hull({10.0, -170.0}, {60.0, 170.0}), 1.0, 1.0, true),
			face(network),
		)
		defer test_download_destroy(&paused)
		test_download_set_maximum_concurrent_requests(&paused, 1)
		test_download_set_state(&paused, .Active)
		test_loop_run_once(&test.run_loop)
		answer_url(t, &test, network, STYLE_URL, with_data(STYLE))
		testing.expect_value(t, test_download_status(&paused).required_tile_count, 5)
		expect_held(t, network, 1)
		test_download_set_state(&paused, .Inactive)
		expect_held(t, network, 0)

		test_download_set_state(&paused, .Active)
		test_loop_run_once(&test.run_loop)
		answer_url(t, &test, network, STYLE_URL, with_data(STYLE))
		tiles := make([dynamic]Resource)
		defer {
			support.destroy_list(&tiles, resource_destroy)
		}
		for {
			tile, responder := stub_file_source_take_first(network, proc(_: ^Resource) -> bool {return true}) or_break
			append(&tiles, tile)
			defer responder_destroy(&responder)
			responder_send(&responder, no_content())
			test_loop_run_once(&test.run_loop)
		}
		if !testing.expect_value(t, len(tiles), 5) {
			return
		}
		testing.expect(t, test_download_status(&paused).download_state == .Inactive)
		for &tile, i in tiles {
			data := &tile.tile_data.?
			format, name, y := Tile_Format.Image, "png", u32(0)
			switch {
			case strings.has_suffix(tile.url, ".mlt"):
				format, name, y = .Mlt, "mlt", 1 // Counted from the south.
			case strings.has_suffix(tile.url, ".mvt"):
				format, name = .Mvt, "mvt"
			}
			url := fmt.tprintf("https://example.com/%d/%d/%d.%s", data.z, data.x, y, name)
			testing.expect_value(t, tile.url, url)
			testing.expect_value(t, data.format, format)
			for &other in tiles[:i] {
				testing.expectf(t, other.url != tile.url, "%s twice", tile.url)
			}
		}
	}
}
