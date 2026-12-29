package mln_engine

// feature: sqlite-cache
@(require) import "base:runtime"
// feature: sqlite-cache
@(require) import "core:os"
// feature: sqlite-cache
@(require) import "core:strings"
// feature: sqlite-cache
@(require) import "core:sys/posix"
import mln_style "mln:style"
// feature: sqlite-cache
@(require) import "mln:support"

// Direct synchronous access to the offline regions in a `Context`'s cache
// database.

// The type of `Offline.database`, which only builds with a cache database
// have.
when HAS_CACHE_DATABASE {
	@(private = "file")
	Offline_Database_Source :: ^Database_File_Source
} else {
	@(private = "file")
	Offline_Database_Source :: struct {}
}

// The offline regions in a `Context`'s cache database, from
// `context_offline`.
//
// Operations run on the cache database's worker thread and wait for the
// result. On builds without a cache database (`sqlite-cache` disabled),
// `context_offline` fails with `Error_Kind.Unsupported`, and so does every
// operation.
//
// The errors live in temp memory. The regions come from the database's
// allocator, which each stores: free one with `offline_region_destroy`.
Offline :: struct {
	database: Offline_Database_Source, // Borrowed: valid while the context lives.
}

when HAS_CACHE_DATABASE {
	// The callback for a database operation and the wait for the result that the
	// operation gives it. Make it with `db_call_make`, hand `reply` to the
	// operation, and take the result with `db_call_wait`.
	@(private)
	Db_Call :: struct($T: typeid) {
		reply:     support.Task(Database_Result(T)), // Owned until the operation takes it.
		rx:        support.Receiver(Database_Result(T)), // Owned.
		allocator: runtime.Allocator, // The database's.
	}

	// Fails with `Error_Kind.Invalid_State` on the database's own thread.
	@(private, require_results)
	db_call_make :: proc($T: typeid, database: ^Database_File_Source) -> (call: Db_Call(T), err: mln_style.Error) {
		if database_file_source_is_on_database_thread(database) {
			return {}, mln_style.error_invalid_state("cannot wait on the cache database from its own callback thread")
		}
		// Nothing drops an item: the receiver outlives the one send.
		allocator := database.arc.allocator
		tx, rx := support.channel_make(Database_Result(T), nil, allocator)
		Reply :: struct {
			tx:        support.Sender(Database_Result(T)), // Owned.
			allocator: runtime.Allocator,
		}
		reply := support.task_make(
			Reply{tx, allocator},
			proc(reply: ^Reply, result: Database_Result(T)) {
				// The error lives in the database thread's temp memory.
				error := database_error_clone(result.err, reply.allocator)
				support.sender_send(reply.tx, Database_Result(T){result.value, error})
			},
			proc(reply: ^Reply) {
				support.sender_destroy(&reply.tx)
			},
			allocator,
		)
		return {reply, rx, allocator}, nil
	}

	// Waits for the operation's result, which the caller owns. Fails with
	// `Error_Kind.Cancelled` when the database drops the callback. Frees `call`.
	@(private, require_results)
	db_call_wait :: proc(call: Db_Call($T)) -> (value: T, err: mln_style.Error) {
		call := call
		defer support.receiver_destroy(&call.rx)
		result, received := support.receiver_recv(call.rx)
		if !received {
			return {}, mln_style.error_cancelled("the cache database shut down before completing the operation")
		}
		defer database_error_destroy(&result.err, call.allocator)
		return result.value, error_from_database_error(result.err)
	}

	// Whether `path` names a regular file, through symlinks.
	@(private = "file", require_results)
	path_is_file :: proc(path: string) -> bool {
		if path_nul_error(path) != nil {
			return false
		}
		metadata: posix.stat_t
		c_path := strings.clone_to_cstring(path, context.temp_allocator)
		return posix.stat(c_path, &metadata) == .OK && posix.S_ISREG(metadata.st_mode)
	}

}

// Creates a region. It does not start downloading until
// `offline_set_region_download_state` activates it. Copies `definition` and
// `metadata`.
offline_create_region :: proc(
	self: ^Offline,
	definition: ^Offline_Region_Definition,
	metadata: []u8,
) -> (
	region: Offline_Region,
	err: mln_style.Error,
) {
	when HAS_CACHE_DATABASE {
		call := db_call_make(Offline_Region, self.database) or_return
		database_file_source_create_offline_region(self.database, definition, metadata, call.reply)
		return db_call_wait(call)
	} else {
		return {}, no_database()
	}
}

// The region `region_id`; `ok` is false when the database has none.
offline_region :: proc(self: ^Offline, region_id: i64) -> (region: Offline_Region, ok: bool, err: mln_style.Error) {
	when HAS_CACHE_DATABASE {
		call := db_call_make(Maybe(Offline_Region), self.database) or_return
		database_file_source_get_offline_region(self.database, region_id, call.reply)
		found := db_call_wait(call) or_return
		region, ok = found.?
		return region, ok, nil
	} else {
		return {}, false, no_database()
	}
}

// Every region in the database. The caller owns the array and its regions.
offline_regions :: proc(self: ^Offline) -> (regions: [dynamic]Offline_Region, err: mln_style.Error) {
	when HAS_CACHE_DATABASE {
		call := db_call_make(Offline_Regions, self.database) or_return
		database_file_source_list_offline_regions(self.database, call.reply)
		return db_call_wait(call)
	} else {
		return nil, no_database()
	}
}

// Copies the regions of another cache database into this one, and returns
// this database's copy of each. A region already present isn't copied
// again. The caller owns the array and its regions.
//
// Fails with `Error_Kind.Invalid_Argument` when `side_database_path` names no
// existing readable database file.
offline_merge_regions :: proc(
	self: ^Offline,
	side_database_path: string,
) -> (
	regions: [dynamic]Offline_Region,
	err: mln_style.Error,
) {
	when HAS_CACHE_DATABASE {
		offline_check_side_database(side_database_path) or_return
		call := db_call_make(Offline_Regions, self.database) or_return
		database_file_source_merge_offline_regions(self.database, side_database_path, call.reply)
		return db_call_wait(call)
	} else {
		return nil, no_database()
	}
}

// Checks that `path` names an existing file that opens for reading. SQLite
// would otherwise take an empty path, `:memory:` or a `file:` URI for an
// in-memory database, and create a missing file.
offline_check_side_database :: proc(path: string) -> (err: mln_style.Error) {
	when HAS_CACHE_DATABASE {
		unreadable :: proc() -> mln_style.Error {
			return mln_style.error_invalid_argument("side database path must name an existing readable database file")
		}
		if path == "" || strings.has_prefix(path, ":") || strings.has_prefix(path, "file:") || !path_is_file(path) {
			return unreadable()
		}
		file, open_err := file_open(path)
		if open_err != nil {
			return unreadable()
		}
		os.close(file)
		return nil
	} else {
		return no_database()
	}
}

// Applies the supplied changes in one database task and returns the
// updated region. Each nil leaves that setting unchanged. A new
// observer sees the download state change in the same update. It runs
// on the database thread, with the same restrictions as
// `offline_set_region_observer`. Use that proc to remove an observer.
//
// A failure leaves the region unchanged. A missing region returns
// `Error_Kind.Not_Found`.
//
// Takes ownership of `metadata` and `observer` (a strong reference) on every
// path.
offline_update_region :: proc(
	self: ^Offline,
	region_id: i64,
	metadata: Maybe(Offline_Region_Metadata),
	observer: ^Offline_Region_Observer,
	download_state: Maybe(Offline_Region_Download_State),
) -> (
	region: Offline_Region,
	err: mln_style.Error,
) {
	when HAS_CACHE_DATABASE {
		call, call_err := db_call_make(Offline_Region, self.database)
		if call_err != nil {
			if unused, ok := metadata.?; ok {
				delete(unused)
			}
			offline_region_observer_release(observer)
			return {}, call_err
		}
		database_file_source_update_offline_region(
			self.database,
			region_id,
			metadata,
			observer,
			download_state,
			call.reply,
		)
		return db_call_wait(call)
	} else {
		if unused, ok := metadata.?; ok {
			delete(unused)
		}
		offline_region_observer_release(observer)
		return {}, no_database()
	}
}

// Replaces a region's metadata and returns the updated region. Copies
// `metadata`.
offline_update_region_metadata :: proc(
	self: ^Offline,
	region_id: i64,
	metadata: []u8,
) -> (
	region: Offline_Region,
	err: mln_style.Error,
) {
	when HAS_CACHE_DATABASE {
		call := db_call_make(Offline_Region, self.database) or_return
		database_file_source_update_offline_metadata(self.database, region_id, metadata, call.reply)
		return db_call_wait(call)
	} else {
		return {}, no_database()
	}
}

// A region's download progress.
offline_region_status :: proc(
	self: ^Offline,
	region_id: i64,
) -> (
	status: Offline_Region_Status,
	err: mln_style.Error,
) {
	when HAS_CACHE_DATABASE {
		call := db_call_make(Offline_Region_Status, self.database) or_return
		database_file_source_get_offline_region_status(self.database, region_id, call.reply)
		return db_call_wait(call)
	} else {
		return {}, no_database()
	}
}

// How long a region's stored resources stay usable.
offline_region_expiry :: proc(
	self: ^Offline,
	region_id: i64,
) -> (
	expiry: Offline_Region_Expiry,
	err: mln_style.Error,
) {
	when HAS_CACHE_DATABASE {
		call := db_call_make(Offline_Region_Expiry, self.database) or_return
		database_file_source_get_offline_region_expiry(self.database, region_id, call.reply)
		return db_call_wait(call)
	} else {
		return {}, no_database()
	}
}

// Replaces the observer for a region's download, or removes it with
// nil. Observer callbacks run on the database thread and must not call
// synchronous `Offline` or cache maintenance procs on the same
// `Context`. Takes ownership of `observer` (a strong reference) on every
// path.
offline_set_region_observer :: proc(
	self: ^Offline,
	region_id: i64,
	observer: ^Offline_Region_Observer,
) -> (
	err: mln_style.Error,
) {
	when HAS_CACHE_DATABASE {
		call, call_err := db_call_make(struct {}, self.database)
		if call_err != nil {
			offline_region_observer_release(observer)
			return call_err
		}
		database_file_source_set_offline_region_observer(self.database, region_id, observer, call.reply)
		_, err = db_call_wait(call)
		return err
	} else {
		offline_region_observer_release(observer)
		return no_database()
	}
}

// Starts or pauses a region's download.
offline_set_region_download_state :: proc(
	self: ^Offline,
	region_id: i64,
	state: Offline_Region_Download_State,
) -> (
	err: mln_style.Error,
) {
	when HAS_CACHE_DATABASE {
		call := db_call_make(struct {}, self.database) or_return
		database_file_source_set_offline_region_download_state(self.database, region_id, state, call.reply)
		_, err = db_call_wait(call)
		return err
	} else {
		return no_database()
	}
}

// Makes each resource of a region stale so maps revalidate it with its
// server when next used, and the next download refreshes it.
offline_invalidate_region :: proc(self: ^Offline, region_id: i64) -> (err: mln_style.Error) {
	when HAS_CACHE_DATABASE {
		call := db_call_make(struct {}, self.database) or_return
		database_file_source_invalidate_offline_region(self.database, region_id, call.reply)
		_, err = db_call_wait(call)
		return err
	} else {
		return no_database()
	}
}

// Deletes a region together with the resources no other region uses.
offline_delete_region :: proc(self: ^Offline, region_id: i64) -> (err: mln_style.Error) {
	when HAS_CACHE_DATABASE {
		call := db_call_make(struct {}, self.database) or_return
		database_file_source_delete_offline_region(self.database, region_id, call.reply)
		_, err = db_call_wait(call)
		return err
	} else {
		return no_database()
	}
}
