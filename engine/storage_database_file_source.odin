package mln_engine

// feature: sqlite-cache
@(require) import "base:runtime"
// feature: sqlite-cache
@(require) import "core:slice"
// feature: sqlite-cache
@(require) import "core:strings"
// feature: sqlite-cache
@(require) import "core:sync"
// feature: sqlite-cache
@(require) import "core:time"
// feature: sqlite-cache
@(require) import "mln:support"
// feature: sqlite-cache
@(require) import "mln:sys/platform"

// The database runs on a worker thread of its own ("DatabaseFileSource"),
// which owns it and runs the tasks of its queue: requests and operations
// reach the worker as tasks, and the responses go to the requests'
// responders.
//
// When created with `database_file_source_with_offline`, the worker also owns
// the offline regions' `Downloads` beside the database, which posts its own
// work directly to the worker's queue.

when HAS_CACHE_DATABASE {
	// How long cache hits' `accessed` timestamps wait, so that the reads of a
	// map load share one write.
	@(private = "file")
	ACCESSED_FLUSH_DELAY :: 250 * time.Millisecond

	// What a database's worker owns, on the database's thread: the database,
	// and optionally the offline regions' downloads. Free it with
	// `database_worker_destroy`.
	@(private)
	Database_Worker :: struct {
		db:        Offline_Database, // Owned.
		downloads: Maybe(Downloads), // Owned.
	}

	// The queue of a database's worker, whose tasks run on the database's
	// thread in the order they were posted. Once the database is destroyed, the
	// worker has ended and the queue discards what is posted to it.
	@(private)
	Database_Queue :: Queue(Database_Worker)

	// Closes the database, then destroys the downloads.
	@(private)
	database_worker_destroy :: proc(self: ^Database_Worker) {
		offline_database_destroy(&self.db)
		if downloads, ok := &self.downloads.?; ok {
			downloads_destroy(downloads)
		}
		self^ = {}
	}

	// Configuration enabling offline region downloads on a `Database_Worker`.
	// Free it with `offline_worker_config_destroy`.
	@(private)
	Offline_Worker_Config :: struct {
		network:  ^File_Source, // Strong; nil for none.
		registry: ^Registry, // Strong.
	}

	@(private)
	offline_worker_config_destroy :: proc(self: ^Offline_Worker_Config) {
		file_source_release(self.network)
		support.arc_release(self.registry)
		self^ = {}
	}

	// The worker of a database at `cache_path`, optionally with offline
	// downloads, whose tasks run from `queue_`.
	//
	// Copies `cache_path`, keeps handles of its own to `queue_`, and takes
	// ownership of `offline`. Returns memory from `allocator`, which the worker
	// also allocates from later; free it with `database_worker_destroy`.
	@(private, require_results)
	database_worker_make :: proc(
		queue_: ^Database_Queue,
		cache_path: string,
		read_only: bool,
		offline: Maybe(Offline_Worker_Config),
		allocator := context.allocator,
	) -> Database_Worker {
		Shared_Due :: struct {
			using arc: support.Arc,
			pending:   bool, // atomic
		}
		Captures :: struct {
			due:       ^Shared_Due, // Strong.
			flush:     Database_Queue, // Owned.
			allocator: runtime.Allocator,
		}
		db := offline_database_open(cache_path, read_only, allocator)
		// A cache hit that leaves `accessed` timestamps to write, while no
		// write is due, makes one due. A failed write isn't retried until
		// the next cache hit, so an idle map stays idle.
		due := support.arc_create(Shared_Due{}, allocator)
		flush := queue_clone(queue_)
		offline_database_set_accessed_callback(
			&db,
			support.closure_create(Captures{due, flush, allocator}, proc(env: rawptr) {
					captures := (^Captures)(env)
					if !sync.atomic_exchange_explicit(&captures.due.pending, true, .Relaxed) {
						due := support.arc_clone(captures.due)
						queue_post_after(
							&captures.flush,
							ACCESSED_FLUSH_DELAY,
							support.task_make(due, proc(due: ^^Shared_Due, worker: ^Database_Worker) {
									sync.atomic_store_explicit(&due^.pending, false, .Relaxed)
									offline_database_flush_accessed(&worker.db)
								}, proc(due: ^^Shared_Due) {
									support.arc_release(due^)
								}, captures.allocator),
						)
					}
				}, proc(captures: ^Captures) {
					support.arc_release(captures.due)
					queue_destroy(&captures.flush)
				}, allocator),
		)
		downloads: Maybe(Downloads)
		if config, ok := offline.?; ok {
			downloads = downloads_make(config.network, queue_clone(queue_), config.registry, allocator)
		}
		return {db = db, downloads = downloads}
	}

	// Answers a request with the stored copy, whatever its freshness: its
	// caching rules say how it may be used. Without a copy, the answer is a
	// `.Not_Found` error.
	@(private = "file")
	database_worker_request :: proc(self: ^Database_Worker, resource: ^Resource, responder: ^Responder) {
		allocator := self.db.allocator
		response: Response
		ok: bool
		if resource.storage_policy != .Volatile {
			response, ok = offline_database_get(&self.db, resource, allocator)
		}
		if !ok {
			response = response_not_found("Not found in offline database", allocator)
		}
		responder_send(responder, response)
	}

	// The region `region_id`, or `Database_Error_Region_Not_Found` when the
	// database has none with that ID. Returns memory from `allocator`; free it
	// with `offline_region_destroy`.
	@(private = "file")
	require_region :: proc(
		db: ^Offline_Database,
		region_id: i64,
		allocator := context.allocator,
	) -> (
		region: Offline_Region,
		err: Database_Error,
	) {
		ok: bool
		region, ok = offline_database_region(db, region_id, allocator) or_return
		if !ok {
			return {}, Database_Error_Region_Not_Found(region_id)
		}
		return region, nil
	}

	// Borrowed: valid while `downloads` holds them.
	@(private = "file")
	require_downloads :: proc(downloads: ^Maybe(Downloads)) -> (required: ^Downloads, err: Database_Error) {
		required, _ = &downloads.?
		if required == nil {
			return nil, Database_Error_Failed("Offline downloads unavailable.")
		}
		return required, nil
	}

	// The `Database` file source: the ambient cache and the offline regions, in
	// an SQLite database that a worker thread owns. The release of its last
	// reference, or `database_file_source_shut_down`, waits for the worker to
	// end, unless it runs on the worker's thread. When the worker's thread
	// can't start, the source logs why, fails each request, and discards the
	// work sent to it.
	//
	// Always shared, as its constructors return it. `&source.cache` and
	// `(^File_Source)(&source.cache)` are the same object as a cache and as a
	// file source, with the same reference count. Crosses threads.
	//
	// A callback that an operation takes is the source's on every path: it runs
	// on the database thread, or is discarded with the work sent after the
	// database stopped. The call owns the result's `value`, which is from the
	// source's allocator, and borrows its `err`: valid until the call returns,
	// as an error lives in temp memory.
	Database_File_Source :: struct {
		using arc:    support.Arc,
		cache:        Cache,
		queue:        Database_Queue, // Owned.
		thread_mutex: sync.Mutex,
		// The worker's thread, until the database shuts down.
		thread:       Maybe(Join_Handle(struct {})), // guarded by thread_mutex. Owned.
	}

	// A database at `cache_path`, created if needed; `":memory:"` keeps it
	// in memory. For ambient caching only; use
	// `database_file_source_with_offline` to also download offline regions.
	//
	// Copies `cache_path`. Returns a strong reference to memory from
	// `allocator`, which the database's thread also uses; release it with
	// `support.arc_release`.
	@(require_results)
	database_file_source_create :: proc(cache_path: string, allocator := context.allocator) -> ^Database_File_Source {
		return database_file_source_start(cache_path, false, nil, allocator)
	}

	// The database at `cache_path`, opened read-only: it answers requests
	// but stores nothing. Returns a strong reference, as
	// `database_file_source_create` does.
	@(require_results)
	database_file_source_read_only :: proc(
		cache_path: string,
		allocator := context.allocator,
	) -> ^Database_File_Source {
		return database_file_source_start(cache_path, true, nil, allocator)
	}

	// A database at `cache_path` whose offline regions download through
	// `network`, which can be nil, and read their styles against `registry`.
	//
	// Takes ownership of `network` and `registry`, a strong reference each.
	// Returns a strong reference, as `database_file_source_create` does.
	@(require_results)
	database_file_source_with_offline :: proc(
		cache_path: string,
		network: ^File_Source,
		registry: ^Registry,
		allocator := context.allocator,
	) -> ^Database_File_Source {
		return database_file_source_start(cache_path, false, Offline_Worker_Config{network, registry}, allocator)
	}

	// Takes ownership of `offline`.
	@(private = "file", require_results)
	database_file_source_start :: proc(
		cache_path: string,
		read_only: bool,
		offline: Maybe(Offline_Worker_Config),
		allocator: runtime.Allocator,
	) -> ^Database_File_Source {
		Captures :: struct {
			own:        Database_Queue, // Owned.
			cache_path: string, // Owned.
			read_only:  bool,
			offline:    Maybe(Offline_Worker_Config), // Owned.
			allocator:  runtime.Allocator,
		}
		queue_ := queue_make(Database_Worker, allocator)
		captures := Captures{queue_clone(&queue_), strings.clone(cache_path, allocator), read_only, offline, allocator}
		work := support.job_make(captures, proc(captures: ^Captures) {
				config := captures.offline
				captures.offline = nil
				worker := database_worker_make(
					&captures.own,
					captures.cache_path,
					captures.read_only,
					config,
					captures.allocator,
				)
				queue_run_until_closed(&captures.own, &worker)
				database_worker_destroy(&worker)
			}, proc(captures: ^Captures) {
				if config, ok := &captures.offline.?; ok {
					offline_worker_config_destroy(config)
				}
				delete(captures.cache_path, captures.allocator)
				queue_destroy(&captures.own)
			}, allocator)
		thread: Maybe(Join_Handle(struct {}))
		if handle, err := spawn("DatabaseFileSource", work, allocator); err == platform.NO_ERROR {
			thread = handle
		} else {
			error := strings.builder_make(context.temp_allocator)
			support.write_rust_os_error(&error, i32(err))
			support.log_event(
				.Error,
				LOG_TARGET_DATABASE,
				"The database's thread didn't start",
				{"error", strings.to_string(error)},
			)
			queue_close(&queue_)
		}
		self := support.arc_create(
			Database_File_Source{queue = queue_, thread = thread},
			database_file_source_destroy,
			allocator,
		)
		self.cache = {
			owner  = &self.arc,
			vtable = &database_file_source_vtable,
		}
		return self
	}

	// Runs cache maintenance on the database thread and reports its result there.
	database_file_source_maintain :: proc(
		self: ^Database_File_Source,
		operation: Cache_Database_Operation,
		callback: support.Task(Database_Result(struct {})),
	) {
		Captures :: struct {
			operation: Cache_Database_Operation,
			callback:  support.Task(Database_Result(struct {})), // Owned.
		}
		database_file_source_invoke(
			self,
			support.task_make(Captures{operation, callback}, proc(captures: ^Captures, worker: ^Database_Worker) {
					err: Database_Error
					switch captures.operation {
					case .Clear:
						err = offline_database_clear_ambient_cache(&worker.db)
					case .Invalidate:
						err = offline_database_invalidate_ambient_cache(&worker.db)
					case .Pack:
						err = offline_database_pack(&worker.db)
					case .Reset:
						if downloads, ok := &worker.downloads.?; ok {
							downloads_clear(downloads)
						}
						err = offline_database_reset_database(&worker.db)
					}
					support.task_run(&captures.callback, Database_Result(struct {}){err = err})
				}, proc(captures: ^Captures) {
					support.task_discard(&captures.callback)
				}, self.arc.allocator),
		)
	}

	// Limits the database to `size` bytes, evicting ambient resources to
	// fit. Offline regions count towards the limit but are never evicted; 0
	// disables the ambient cache. The callback runs on the database thread.
	database_file_source_set_maximum_ambient_cache_size :: proc(
		self: ^Database_File_Source,
		size: u64,
		callback: support.Task(Database_Result(struct {})),
	) {
		Captures :: struct {
			size:     u64,
			callback: support.Task(Database_Result(struct {})), // Owned.
		}
		database_file_source_invoke(
			self,
			support.task_make(Captures{size, callback}, proc(captures: ^Captures, worker: ^Database_Worker) {
					err := offline_database_set_maximum_ambient_cache_size(&worker.db, captures.size)
					support.task_run(&captures.callback, Database_Result(struct {}){err = err})
				}, proc(captures: ^Captures) {
					support.task_discard(&captures.callback)
				}, self.arc.allocator),
		)
	}

	// Lists every region in the database. The callback runs on the database thread.
	database_file_source_list_offline_regions :: proc(
		self: ^Database_File_Source,
		callback: support.Task(Database_Result(Offline_Regions)),
	) {
		Callback_ :: support.Task(Database_Result(Offline_Regions))
		database_file_source_invoke(self, support.task_make(callback, proc(callback: ^Callback_, t: ^Database_Worker) {
					regions, err := offline_database_list_regions(&t.db, t.db.allocator)
					support.task_run(callback, Database_Result(Offline_Regions){regions, err})
				}, proc(callback: ^Callback_) {
					support.task_discard(callback)
				}, self.arc.allocator))
	}

	// Gets the region `region_id`, or nil if the database has none with
	// that id. The callback runs on the database thread.
	database_file_source_get_offline_region :: proc(
		self: ^Database_File_Source,
		region_id: i64,
		callback: support.Task(Database_Result(Maybe(Offline_Region))),
	) {
		Captures :: struct {
			region_id: i64,
			callback:  support.Task(Database_Result(Maybe(Offline_Region))), // Owned.
		}
		database_file_source_invoke(
			self,
			support.task_make(Captures{region_id, callback}, proc(captures: ^Captures, t: ^Database_Worker) {
					result: Database_Result(Maybe(Offline_Region))
					region, ok, err := offline_database_region(&t.db, captures.region_id, t.db.allocator)
					if ok {
						result.value = region
					}
					result.err = err
					support.task_run(&captures.callback, result)
				}, proc(captures: ^Captures) {
					support.task_discard(&captures.callback)
				}, self.arc.allocator),
		)
	}

	// Creates a region. The region starts inactive;
	// `database_file_source_set_offline_region_download_state` starts its
	// download. The callback runs on the database thread. Copies `definition`
	// and `metadata`.
	database_file_source_create_offline_region :: proc(
		self: ^Database_File_Source,
		definition: ^Offline_Region_Definition,
		metadata: []u8,
		callback: support.Task(Database_Result(Offline_Region)),
	) {
		Captures :: struct {
			definition: Offline_Region_Definition, // Owned.
			metadata:   Offline_Region_Metadata, // Owned.
			callback:   support.Task(Database_Result(Offline_Region)), // Owned.
		}
		allocator := self.arc.allocator
		captures := Captures {
			offline_region_definition_clone(definition, allocator),
			slice.clone_to_dynamic(metadata, allocator),
			callback,
		}
		database_file_source_invoke(self, support.task_make(captures, proc(captures: ^Captures, t: ^Database_Worker) {
					region, err := offline_database_create_region(
						&t.db,
						&captures.definition,
						captures.metadata[:],
						t.db.allocator,
					)
					support.task_run(&captures.callback, Database_Result(Offline_Region){region, err})
				}, proc(captures: ^Captures) {
					offline_region_definition_destroy(&captures.definition)
					delete(captures.metadata)
					support.task_discard(&captures.callback)
				}, allocator))
	}

	// Replaces the region's metadata, and gives the updated region. Fails
	// when the database has no region `region_id`. The callback runs on the
	// database thread. Copies `metadata`.
	database_file_source_update_offline_metadata :: proc(
		self: ^Database_File_Source,
		region_id: i64,
		metadata: []u8,
		callback: support.Task(Database_Result(Offline_Region)),
	) {
		Captures :: struct {
			region_id: i64,
			metadata:  Offline_Region_Metadata, // Owned.
			callback:  support.Task(Database_Result(Offline_Region)), // Owned.
		}
		allocator := self.arc.allocator
		captures := Captures{region_id, slice.clone_to_dynamic(metadata, allocator), callback}
		update :: proc(
			db: ^Offline_Database,
			region_id: i64,
			metadata: []u8,
		) -> (
			region: Offline_Region,
			err: Database_Error,
		) {
			before := require_region(db, region_id, db.allocator) or_return
			offline_region_destroy(&before)
			updated := offline_database_update_metadata(db, region_id, metadata, db.allocator) or_return
			delete(updated)
			return require_region(db, region_id, db.allocator)
		}
		database_file_source_invoke(self, support.task_make(captures, proc(captures: ^Captures, t: ^Database_Worker) {
					region, err := update(&t.db, captures.region_id, captures.metadata[:])
					support.task_run(&captures.callback, Database_Result(Offline_Region){region, err})
				}, proc(captures: ^Captures) {
					delete(captures.metadata)
					support.task_discard(&captures.callback)
				}, allocator))
	}

	// Sets the region's only observer, replacing the previous one; nil
	// removes it. Its methods run on the database thread. Fails when the
	// database has no region `region_id`. Takes ownership of `observer`, a
	// strong reference.
	database_file_source_set_offline_region_observer :: proc(
		self: ^Database_File_Source,
		region_id: i64,
		observer: ^Offline_Region_Observer,
		callback: support.Task(Database_Result(struct {})),
	) {
		Captures :: struct {
			region_id: i64,
			observer:  ^Offline_Region_Observer, // Strong; nil for none.
			callback:  support.Task(Database_Result(struct {})), // Owned.
		}
		// Takes ownership of `observer`: on failure it is released before the
		// callback runs.
		set :: proc(t: ^Database_Worker, region_id: i64, observer: ^Offline_Region_Observer) -> (err: Database_Error) {
			observer := observer
			defer offline_region_observer_release(observer)
			downloads := require_downloads(&t.downloads) or_return
			download := downloads_download(downloads, &t.db, region_id) or_return
			taken := observer
			observer = nil
			offline_download_set_observer(download, taken)
			return nil
		}
		captures := Captures{region_id, observer, callback}
		database_file_source_invoke(self, support.task_make(captures, proc(captures: ^Captures, t: ^Database_Worker) {
					observer := captures.observer
					captures.observer = nil
					err := set(t, captures.region_id, observer)
					support.task_run(&captures.callback, Database_Result(struct {}){err = err})
				}, proc(captures: ^Captures) {
					offline_region_observer_release(captures.observer)
					support.task_discard(&captures.callback)
				}, self.arc.allocator))
	}

	// Starts or stops the region's download. Fails when the database has no
	// region `region_id`. The callback runs on the database thread.
	database_file_source_set_offline_region_download_state :: proc(
		self: ^Database_File_Source,
		region_id: i64,
		download_state: Offline_Region_Download_State,
		callback: support.Task(Database_Result(struct {})),
	) {
		Captures :: struct {
			region_id:      i64,
			download_state: Offline_Region_Download_State,
			callback:       support.Task(Database_Result(struct {})), // Owned.
		}
		set :: proc(
			t: ^Database_Worker,
			region_id: i64,
			state: Offline_Region_Download_State,
		) -> (
			err: Database_Error,
		) {
			downloads := require_downloads(&t.downloads) or_return
			download := downloads_download(downloads, &t.db, region_id) or_return
			offline_download_set_state(download, state)
			return nil
		}
		captures := Captures{region_id, download_state, callback}
		database_file_source_invoke(self, support.task_make(captures, proc(captures: ^Captures, t: ^Database_Worker) {
					err := set(t, captures.region_id, captures.download_state)
					support.task_run(&captures.callback, Database_Result(struct {}){err = err})
				}, proc(captures: ^Captures) {
					support.task_discard(&captures.callback)
				}, self.arc.allocator))
	}

	// Makes the changes that each argument that isn't nil holds, as
	// `database_file_source_update_offline_metadata`,
	// `database_file_source_set_offline_region_observer` and
	// `database_file_source_set_offline_region_download_state` would, in one
	// task, and gives the updated region. `observer` replaces the region's
	// observer. A failure changes nothing: the metadata is saved before the
	// observer and the download state, which can't fail, change. Fails when the
	// database has no region `region_id`.
	//
	// Takes ownership of `metadata` and of `observer`, a strong reference.
	database_file_source_update_offline_region :: proc(
		self: ^Database_File_Source,
		region_id: i64,
		metadata: Maybe(Offline_Region_Metadata),
		observer: ^Offline_Region_Observer,
		download_state: Maybe(Offline_Region_Download_State),
		callback: support.Task(Database_Result(Offline_Region)),
	) {
		Captures :: struct {
			region_id:      i64,
			metadata:       Maybe(Offline_Region_Metadata), // Owned.
			observer:       ^Offline_Region_Observer, // Strong; nil for none.
			download_state: Maybe(Offline_Region_Download_State),
			callback:       support.Task(Database_Result(Offline_Region)), // Owned.
		}
		// Uses up the metadata and the observer, which are freed before the
		// callback runs.
		update :: proc(t: ^Database_Worker, captures: ^Captures) -> (region: Offline_Region, err: Database_Error) {
			metadata, has_metadata := captures.metadata.?
			captures.metadata = nil
			defer delete(metadata)
			observer := captures.observer
			captures.observer = nil
			defer offline_region_observer_release(observer)

			found := require_region(&t.db, captures.region_id, t.db.allocator) or_return
			// What returns it zeroes it.
			defer offline_region_destroy(&found)
			download: ^Offline_Download
			if observer != nil || captures.download_state != nil {
				downloads := require_downloads(&t.downloads) or_return
				download = downloads_download(downloads, &t.db, captures.region_id) or_return
			}
			if has_metadata {
				updated := offline_database_update_metadata(
					&t.db,
					captures.region_id,
					metadata[:],
					found.allocator,
				) or_return
				delete(found.metadata)
				found.metadata = updated
			}
			if download != nil {
				if observer != nil {
					taken := observer
					observer = nil
					offline_download_set_observer(download, taken)
				}
				if state, ok := captures.download_state.?; ok {
					offline_download_set_state(download, state)
				}
			}
			region = found
			found = {}
			return region, nil
		}
		captures := Captures{region_id, metadata, observer, download_state, callback}
		database_file_source_invoke(self, support.task_make(captures, proc(captures: ^Captures, t: ^Database_Worker) {
					region, err := update(t, captures)
					support.task_run(&captures.callback, Database_Result(Offline_Region){region, err})
				}, proc(captures: ^Captures) {
					if unused, ok := captures.metadata.?; ok {
						delete(unused)
					}
					offline_region_observer_release(captures.observer)
					support.task_discard(&captures.callback)
				}, self.arc.allocator))
	}

	// Gives the region's download progress. Fails when the database has no
	// region `region_id`. The callback runs on the database thread.
	database_file_source_get_offline_region_status :: proc(
		self: ^Database_File_Source,
		region_id: i64,
		callback: support.Task(Database_Result(Offline_Region_Status)),
	) {
		Captures :: struct {
			region_id: i64,
			callback:  support.Task(Database_Result(Offline_Region_Status)), // Owned.
		}
		get :: proc(t: ^Database_Worker, region_id: i64) -> (status: Offline_Region_Status, err: Database_Error) {
			downloads := require_downloads(&t.downloads) or_return
			download := downloads_download(downloads, &t.db, region_id) or_return
			return offline_download_status(download, &t.db), nil
		}
		captures := Captures{region_id, callback}
		database_file_source_invoke(self, support.task_make(captures, proc(captures: ^Captures, t: ^Database_Worker) {
					status, err := get(t, captures.region_id)
					support.task_run(&captures.callback, Database_Result(Offline_Region_Status){status, err})
				}, proc(captures: ^Captures) {
					support.task_discard(&captures.callback)
				}, self.arc.allocator))
	}

	// Gives how long the region's stored resources stay usable. Fails when
	// the database has no region `region_id`. The callback runs on the
	// database thread.
	database_file_source_get_offline_region_expiry :: proc(
		self: ^Database_File_Source,
		region_id: i64,
		callback: support.Task(Database_Result(Offline_Region_Expiry)),
	) {
		Captures :: struct {
			region_id: i64,
			callback:  support.Task(Database_Result(Offline_Region_Expiry)), // Owned.
		}
		get :: proc(db: ^Offline_Database, region_id: i64) -> (expiry: Offline_Region_Expiry, err: Database_Error) {
			region := require_region(db, region_id, db.allocator) or_return
			offline_region_destroy(&region)
			return offline_database_region_expiry(db, region_id)
		}
		captures := Captures{region_id, callback}
		database_file_source_invoke(self, support.task_make(captures, proc(captures: ^Captures, t: ^Database_Worker) {
					expiry, err := get(&t.db, captures.region_id)
					support.task_run(&captures.callback, Database_Result(Offline_Region_Expiry){expiry, err})
				}, proc(captures: ^Captures) {
					support.task_discard(&captures.callback)
				}, self.arc.allocator))
	}

	// Copies the regions of another database, and the resources and tiles
	// they use, into this one. Identical regions become one. The side
	// database is only read and must already use the current schema. The
	// callback runs on the database thread. Copies `side_database_path`.
	database_file_source_merge_offline_regions :: proc(
		self: ^Database_File_Source,
		side_database_path: string,
		callback: support.Task(Database_Result(Offline_Regions)),
	) {
		Captures :: struct {
			side_database_path: string, // Owned.
			callback:           support.Task(Database_Result(Offline_Regions)), // Owned.
			allocator:          runtime.Allocator,
		}
		allocator := self.arc.allocator
		captures := Captures{strings.clone(side_database_path, allocator), callback, allocator}
		database_file_source_invoke(self, support.task_make(captures, proc(captures: ^Captures, t: ^Database_Worker) {
					regions, err := offline_database_merge_database(&t.db, captures.side_database_path, t.db.allocator)
					support.task_run(&captures.callback, Database_Result(Offline_Regions){regions, err})
				}, proc(captures: ^Captures) {
					delete(captures.side_database_path, captures.allocator)
					support.task_discard(&captures.callback)
				}, allocator))
	}

	// Stops the region's download and deletes the region, evicting the
	// resources no other region uses. Fails when the database has no region
	// `region_id`. The callback runs on the database thread.
	database_file_source_delete_offline_region :: proc(
		self: ^Database_File_Source,
		region_id: i64,
		callback: support.Task(Database_Result(struct {})),
	) {
		Captures :: struct {
			region_id: i64,
			callback:  support.Task(Database_Result(struct {})), // Owned.
		}
		remove :: proc(t: ^Database_Worker, region_id: i64) -> (err: Database_Error) {
			region := require_region(&t.db, region_id, t.db.allocator) or_return
			defer offline_region_destroy(&region)
			if downloads, ok := &t.downloads.?; ok {
				if download, removed := downloads_remove(downloads, region_id); removed {
					offline_download_destroy(&download)
				}
			}
			return offline_database_delete_region(&t.db, &region)
		}
		captures := Captures{region_id, callback}
		database_file_source_invoke(self, support.task_make(captures, proc(captures: ^Captures, t: ^Database_Worker) {
					err := remove(t, captures.region_id)
					support.task_run(&captures.callback, Database_Result(struct {}){err = err})
				}, proc(captures: ^Captures) {
					support.task_discard(&captures.callback)
				}, self.arc.allocator))
	}

	// Makes the region's resources stale, so maps revalidate them with
	// their server when they next use them, and its next download refreshes
	// them, which transfers nothing for resources that haven't changed.
	// Resources that must revalidate can't be used until they have. The
	// callback runs on the database thread.
	database_file_source_invalidate_offline_region :: proc(
		self: ^Database_File_Source,
		region_id: i64,
		callback: support.Task(Database_Result(struct {})),
	) {
		Captures :: struct {
			region_id: i64,
			callback:  support.Task(Database_Result(struct {})), // Owned.
		}
		invalidate :: proc(db: ^Offline_Database, region_id: i64) -> (err: Database_Error) {
			region := require_region(db, region_id, db.allocator) or_return
			offline_region_destroy(&region)
			return offline_database_invalidate_region(db, region_id)
		}
		captures := Captures{region_id, callback}
		database_file_source_invoke(self, support.task_make(captures, proc(captures: ^Captures, t: ^Database_Worker) {
					err := invalidate(&t.db, captures.region_id)
					support.task_run(&captures.callback, Database_Result(struct {}){err = err})
				}, proc(captures: ^Captures) {
					support.task_discard(&captures.callback)
				}, self.arc.allocator))
	}

	// Whether the current thread is this database's worker thread.
	@(require_results)
	database_file_source_is_on_database_thread :: proc(self: ^Database_File_Source) -> bool {
		sync.guard(&self.thread_mutex)
		thread, ok := &self.thread.?
		return ok && join_handle_thread_id(thread) == platform.thread_current_id()
	}

	// Runs `f` on the database thread, after the requests and operations
	// sent before it. Takes ownership of `f`.
	@(private)
	database_file_source_invoke :: proc(self: ^Database_File_Source, f: support.Task(^Database_Worker)) {
		queue_post(&self.queue, f)
	}

	// Stops the database, as the release of its last reference does, for an
	// owner that must know its worker has ended although the database may be
	// held elsewhere. The first call waits for the worker, unless it runs on
	// the worker's thread; a later call returns at once, so one owner shuts it
	// down. The work sent after is discarded, and requests fail as when the
	// thread didn't start.
	database_file_source_shut_down :: proc(self: ^Database_File_Source) {
		queue_stop(&self.queue)
		// Released before the join, as the thread may load from this source
		// meanwhile.
		sync.mutex_lock(&self.thread_mutex)
		thread, ok := self.thread.?
		self.thread = nil
		sync.mutex_unlock(&self.thread_mutex)
		if !ok {
			return
		}
		if join_handle_thread_id(&thread) != platform.thread_current_id() {
			join_handle_join(thread)
		} else {
			join_handle_destroy(&thread)
		}
	}

	// Shuts the database down.
	database_file_source_destroy :: proc(self: ^Database_File_Source) {
		if self.queue.inner == nil {
			return
		}
		database_file_source_shut_down(self)
		queue_destroy(&self.queue)
	}

	@(private = "file", rodata)
	database_file_source_vtable := Cache_VTable {
		file_source = {load = database_file_source_load, can_request = database_file_source_can_request},
		put = database_file_source_put,
	}

	// `Cache_VTable.put` of a `Database_File_Source`.
	@(private = "file")
	database_file_source_put :: proc(cache: ^Cache, resource: ^Resource, response: ^Response) {
		if !is_storable(resource, response) {
			return
		}
		self := container_of(cache, Database_File_Source, "cache")
		allocator := self.arc.allocator
		Captures :: struct {
			resource: Resource, // Owned.
			response: Response, // Owned.
		}
		captures := Captures{resource_clone(resource, allocator), response_clone(response, allocator)}
		database_file_source_invoke(self, support.task_make(captures, proc(captures: ^Captures, t: ^Database_Worker) {
					_, _ = offline_database_put(&t.db, &captures.resource, &captures.response)
				}, proc(captures: ^Captures) {
					resource_destroy(&captures.resource)
					response_destroy(&captures.response)
				}, allocator))
	}

	// `File_Source_VTable.load` of a `Database_File_Source`. Takes ownership of
	// `responder`.
	@(private = "file")
	database_file_source_load :: proc(file_source: ^File_Source, resource: ^Resource, responder: Responder) {
		self := container_of((^Cache)(file_source), Database_File_Source, "cache")
		responder := responder
		allocator := self.arc.allocator
		sync.mutex_lock(&self.thread_mutex)
		no_thread := self.thread == nil
		sync.mutex_unlock(&self.thread_mutex)
		if no_thread || queue_is_closed(&self.queue) {
			error := resource_error_make(.Other, "The database's thread isn't running.")
			responder_send(&responder, response_error(error, allocator))
			responder_destroy(&responder)
			return
		}
		Captures :: struct {
			resource:  Resource, // Owned.
			responder: Responder, // Owned.
		}
		captures := Captures{resource_clone(resource, allocator), responder}
		database_file_source_invoke(
			self,
			support.task_make(captures, proc(captures: ^Captures, worker: ^Database_Worker) {
					if !responder_is_cancelled(&captures.responder) {
						database_worker_request(worker, &captures.resource, &captures.responder)
					}
				}, proc(captures: ^Captures) {
					resource_destroy(&captures.resource)
					responder_destroy(&captures.responder)
				}, allocator),
		)
	}

	// `File_Source_VTable.can_request` of a `Database_File_Source`.
	@(private = "file")
	database_file_source_can_request :: proc(file_source: ^File_Source, resource: ^Resource) -> bool {
		return can_cache(resource)
	}
}

// What only the benchmarks need.
when HAS_CACHE_DATABASE && FEATURE_BENCH {
	// `database_file_source_with_offline`'s worker at `cache_path`, and the
	// queue that it and its downloads post to, with no thread: the caller
	// runs the queue.
	//
	// Takes ownership of `network` and `registry`, a strong reference each.
	// Returns memory from `allocator`; free the two with `queue_destroy` and
	// `database_worker_destroy`.
	@(private, require_results)
	database_file_source_region_worker :: proc(
		cache_path: string,
		network: ^File_Source,
		registry: ^Registry,
		allocator := context.allocator,
	) -> (
		queue_: Database_Queue,
		worker: Database_Worker,
	) {
		queue_ = queue_make(Database_Worker, allocator)
		worker = database_worker_make(&queue_, cache_path, false, Offline_Worker_Config{network, registry}, allocator)
		return queue_, worker
	}
}

// What the tests and the benchmarks need.
when HAS_CACHE_DATABASE && (ODIN_TEST || FEATURE_BENCH) {
	// Waits until every request and operation posted before this call has
	// finished on the database thread.
	database_file_source_flush :: proc(self: ^Database_File_Source) {
		done: sync.One_Shot_Event
		// Signalled also when the database is gone and discards the task.
		database_file_source_invoke(
			self,
			support.task_make(
				&done,
				proc(_: ^^sync.One_Shot_Event, _: ^Database_Worker) {},
				proc(done: ^^sync.One_Shot_Event) {sync.one_shot_event_signal(done^)},
				self.arc.allocator,
			),
		)
		sync.one_shot_event_wait(&done)
	}
}

// What only the tests need.
when HAS_CACHE_DATABASE && ODIN_TEST {
	// Holds the database thread until the guard is destroyed (`pause`). Returns
	// memory from `allocator`; free it with `paused_destroy`.
	@(private, require_results)
	database_file_source_pause :: proc(self: ^Database_File_Source, allocator := context.allocator) -> Paused {
		paused, hold := pause(allocator)
		database_file_source_invoke(self, support.task_make(hold, proc(hold: ^support.Job, _: ^Database_Worker) {
					support.job_run(hold)
				}, proc(hold: ^support.Job) {
					support.job_discard(hold)
				}, self.arc.allocator))
		paused_wait(&paused)
		return paused
	}

	// Whether a task waits on the database thread for its time to come,
	// such as a write of cache hits' `accessed` timestamps.
	@(private, require_results)
	database_file_source_has_timed_task :: proc(self: ^Database_File_Source) -> bool {
		_, waits := queue_next_deadline(&self.queue)
		return waits
	}
}
