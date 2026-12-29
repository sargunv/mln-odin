package mln_engine

// feature: sqlite-cache
@(require) import "base:runtime"
// feature: sqlite-cache
@(require) import "core:fmt"
// feature: sqlite-cache
@(require) import "core:strings"
// feature: sqlite-cache
@(require) import "core:sys/posix"
// feature: sqlite-cache
@(require) import mln_style "mln:style"
// feature: sqlite-cache
@(require) import "mln:support"
// feature: sqlite-cache
@(require) import "mln:sys/sqlite3"
// feature: sqlite-cache
@(require) import rusqlite "mln:third_party/rusqlite"

// Failures are `Database_Error`s, returned last and handled by
// `offline_database_handle_error`. `offline_database_put_region_resource(s)`
// handle their errors themselves.
//
// Statements come from rusqlite's per-connection statement cache
// (`connection_prepare_cached`), so they go with the connection.
//
// A cache hit queues its row's `accessed` timestamp instead of writing it in
// a transaction of its own.
// The owner flushes the queue (`offline_database_flush_accessed`, see
// `offline_database_set_accessed_callback`); closing the database, changing
// its path, reopening it read-only, resizing the cache, deleting a region and
// a full queue flush it too, and `offline_database_put`'s eviction writes it in
// its own transaction.

when HAS_CACHE_DATABASE {
	// The most rows whose `accessed` timestamp waits to be written. Reads of
	// other rows while the queue is full don't update their timestamps.
	@(private)
	MAX_PENDING_ACCESSED :: 4096

	// Why a database operation failed; nil is success. The text lives in temp
	// memory: a keeper clones it with `database_error_clone`.
	Database_Error :: union {
		Database_Error_Sqlite,
		Database_Error_Io,
		Database_Error_Failed,
		Database_Error_Invalid_Argument,
		Database_Error_Region_Not_Found,
	}

	// SQLite failed with the extended result `code`.
	Database_Error_Sqlite :: struct {
		code:    i32,
		message: string,
	}

	// A file operation failed with the OS error `code`.
	Database_Error_Io :: struct {
		code:    i32,
		message: string,
	}

	// The operation failed, such as on a malformed region definition in the
	// database.
	Database_Error_Failed :: distinct string

	// An argument was invalid, such as a region definition's zoom range.
	Database_Error_Invalid_Argument :: distinct string

	// The database has no offline region with this ID.
	Database_Error_Region_Not_Found :: distinct i64

	// A result as the argument of a callback: `value` is zero when `err` is
	// set. Who owns each is the callback's contract.
	Database_Result :: struct($T: typeid) {
		value: T,
		err:   Database_Error,
	}

	// Copies `err` and its text; nil stays nil. Returns memory from
	// `allocator`; free it with `database_error_destroy`.
	@(require_results)
	database_error_clone :: proc(err: Database_Error, allocator := context.allocator) -> Database_Error {
		switch e in err {
		case Database_Error_Sqlite:
			return Database_Error_Sqlite{e.code, strings.clone(e.message, allocator)}
		case Database_Error_Io:
			return Database_Error_Io{e.code, strings.clone(e.message, allocator)}
		case Database_Error_Failed:
			return Database_Error_Failed(strings.clone(string(e), allocator))
		case Database_Error_Invalid_Argument:
			return Database_Error_Invalid_Argument(strings.clone(string(e), allocator))
		case Database_Error_Region_Not_Found:
			return e
		}
		return nil
	}

	// Frees an error that `database_error_clone` made in `allocator`.
	database_error_destroy :: proc(err: ^Database_Error, allocator := context.allocator) {
		switch e in err {
		case Database_Error_Sqlite:
			delete(e.message, allocator)
		case Database_Error_Io:
			delete(e.message, allocator)
		case Database_Error_Failed:
			delete(string(e), allocator)
		case Database_Error_Invalid_Argument:
			delete(string(e), allocator)
		case Database_Error_Region_Not_Found:
		}
		err^ = nil
	}

	// Writes the message, or `no offline region has ID <id>`, and nothing for
	// nil.
	database_error_format :: proc(b: ^strings.Builder, err: Database_Error) {
		switch e in err {
		case Database_Error_Sqlite:
			strings.write_string(b, e.message)
		case Database_Error_Io:
			strings.write_string(b, e.message)
		case Database_Error_Failed:
			strings.write_string(b, string(e))
		case Database_Error_Invalid_Argument:
			strings.write_string(b, string(e))
		case Database_Error_Region_Not_Found:
			fmt.sbprintf(b, "no offline region has ID %d", i64(e))
		}
	}

	// The text of `database_error_format`, in temp memory.
	@(private)
	database_error_text :: proc(err: Database_Error) -> string {
		b := strings.builder_make(context.temp_allocator)
		database_error_format(&b, err)
		return strings.to_string(b)
	}

	// A `Database_Error_Sqlite` with the error's extended code, or
	// `SQLITE_ERROR` for one that isn't SQLite's. nil gives nil.
	@(private)
	database_error_from_error :: proc(e: rusqlite.Error) -> Database_Error {
		if e == nil {
			return nil
		}
		code := rusqlite.error_sqlite_extended_error_code(e) or_else .ERROR
		b := strings.builder_make(context.temp_allocator)
		rusqlite.error_format(&b, e)
		return Database_Error_Sqlite{i32(code), strings.to_string(b)}
	}

	// The error of a column of an unexpected type. nil gives nil.
	@(private)
	database_error_from_from_sql_error :: proc(e: rusqlite.From_Sql_Error) -> Database_Error {
		if e == nil {
			return nil
		}
		b := strings.builder_make(context.temp_allocator)
		rusqlite.from_sql_error_format(&b, e)
		return Database_Error_Sqlite{i32(sqlite3.Result.ERROR), strings.to_string(b)}
	}

	// `Database_Error_Invalid_Argument` for an invalid argument and
	// `Database_Error_Failed` otherwise, with the message of `e`, which it
	// shares. nil gives nil.
	@(private)
	database_error_from_style_error :: proc(e: mln_style.Error) -> Database_Error {
		if e == nil {
			return nil
		}
		if e.kind == .Invalid_Argument {
			return Database_Error_Invalid_Argument(e.message)
		}
		return Database_Error_Failed(e.message)
	}

	// `Error_Kind.Invalid_Argument` for `Database_Error_Invalid_Argument`,
	// `.Not_Found` for `Database_Error_Region_Not_Found`, and `.Failed`
	// otherwise. nil gives nil.
	error_from_database_error :: proc(error: Database_Error) -> mln_style.Error {
		if error == nil {
			return nil
		}
		kind := mln_style.Error_Kind.Failed
		#partial switch _ in error {
		case Database_Error_Invalid_Argument:
			kind = .Invalid_Argument
		case Database_Error_Region_Not_Found:
			kind = .Not_Found
		}
		return mln_style.error_make(kind, database_error_text(error))
	}

	@(private = "file")
	delete_file :: proc(filename: string) -> Database_Error {
		// `unlink` would cut the name at its NUL. This error has no OS code.
		if strings.index_byte(filename, 0) >= 0 {
			what := "file name contained an unexpected NUL byte"
			return Database_Error_Io{0, fmt.tprintf("Could not delete file %s: %s", filename, what)}
		}
		if posix.unlink(strings.clone_to_cstring(filename, context.temp_allocator)) == .OK {
			return nil
		}
		errno := posix.errno()
		if errno == .ENOENT {
			return nil
		}
		code := i32(errno)
		b := strings.builder_make(context.temp_allocator)
		support.write_rust_os_error(&b, code)
		what, _, _ := support.split_once(strings.to_string(b), " (os error")
		return Database_Error_Io{code, fmt.tprintf("Could not delete file %s: %s", filename, what)}
	}

	// An offline database, which one thread at a time uses. It may move between
	// calls. Free it with `offline_database_destroy`. Crosses threads.
	@(private)
	Offline_Database :: struct {
		path:                         string, // Owned.
		// Owned; nil while it isn't open. Its statements borrow it: none lives
		// across a call.
		db:                           Maybe(rusqlite.Connection),
		maximum_ambient_cache_size:   u64,
		current_ambient_cache_size:   Maybe(u64),
		autopack:                     bool,
		read_only:                    bool,

		// `accessed` timestamps (seconds) of cache hits not yet written, by
		// row id.
		pending_resource_accessed:    mln_style.Sorted_Map(i64, i64), // Owned.
		pending_tile_accessed:        mln_style.Sorted_Map(i64, i64), // Owned.
		// Set when `offline_database_put`'s eviction wrote the pending
		// timestamps in its transaction, so they are discarded once it commits.
		pending_applied_for_eviction: bool,
		// The last flush failed: a full queue waits for the next scheduled
		// flush instead of retrying on every read.
		accessed_flush_failed:        bool,
		accessed_callback:            Maybe(support.Closure(proc(env: rawptr))), // Owned.
		allocator:                    runtime.Allocator,
	}

	// Flushes the pending timestamps and closes the database.
	@(private)
	offline_database_destroy :: proc(self: ^Offline_Database) {
		offline_database_cleanup(self)
		delete(self.path, self.allocator)
		mln_style.sorted_map_destroy(&self.pending_resource_accessed)
		mln_style.sorted_map_destroy(&self.pending_tile_accessed)
		if callback, ok := &self.accessed_callback.?; ok {
			support.closure_destroy(callback)
		}
		self^ = {}
	}

	// Opens the database at `path`, which it copies, in either read-write
	// (`read_only` false) or read-only (`read_only` true) mode. Read-only opens
	// never create, migrate, or delete the database file. Returns memory from
	// `allocator`; free it with `offline_database_destroy`.
	@(private, require_results)
	offline_database_open :: proc(path: string, read_only: bool, allocator := context.allocator) -> Offline_Database {
		db := Offline_Database {
			path                       = strings.clone(path, allocator),
			maximum_ambient_cache_size = DEFAULT_MAX_CACHE_SIZE,
			autopack                   = true,
			read_only                  = read_only,
			pending_resource_accessed  = mln_style.sorted_map_make(i64, i64, nil, nil, allocator = allocator),
			pending_tile_accessed      = mln_style.sorted_map_make(i64, i64, nil, nil, allocator = allocator),
			allocator                  = allocator,
		}
		// Assume that we can't open the database right now and work with an
		// empty database object.
		if err := offline_database_initialize(&db); err != nil {
			offline_database_handle_error(&db, err, "open database")
		}
		return db
	}

	@(private = "file")
	offline_database_cleanup :: proc(self: ^Offline_Database) {
		offline_database_flush_accessed(self)
		offline_database_discard_pending_accessed(self)
		self.current_ambient_cache_size = nil
		offline_database_close(self)
	}

	@(private = "file")
	offline_database_close :: proc(self: ^Offline_Database) {
		if db, open := &self.db.?; open {
			rusqlite.connection_destroy(db)
		}
		self.db = nil
	}

	@(private)
	offline_database_disabled :: proc(self: ^Offline_Database) -> bool {
		if self.maximum_ambient_cache_size != 0 {
			return false
		}

		has_region, _, err := offline_database_query_row(
			self,
			"SELECT EXISTS(SELECT 1 FROM regions)",
			proc(row: ^rusqlite.Row, allocator: runtime.Allocator) -> (value: bool, err: Database_Error) {
				exists := offline_database_row_get(row, i64, 0, allocator) or_return
				return exists != 0, nil
			},
		)
		// An error or no row reads as false.
		offline_database_report(self, err, "check regions")
		return !has_region
	}

	@(private)
	offline_database_handle_error :: proc(self: ^Offline_Database, error: Database_Error, action: string) {
		switch e in error {
		case Database_Error_Sqlite:
			primary_code := e.code & 0xff
			if primary_code == i32(sqlite3.Result.NOTADB) ||
			   primary_code == i32(sqlite3.Result.CORRUPT) ||
			   e.code == i32(sqlite3.Result.READONLY_DBMOVED) {
				// The database was corruped, moved away, or deleted.
				// We're going to start fresh with a clean slate for the
				// next operation.
				support.log_event(
					.Error,
					LOG_TARGET_DATABASE,
					"Offline database operation failed",
					{"code", i64(primary_code)},
					{"action", support.Str(action)},
					{"error", e.message},
				)
				if !self.read_only {
					if io_ex := offline_database_remove_existing(self); io_ex != nil {
						offline_database_handle_error(self, io_ex, action)
					}
				}
			} else {
				// We treat the error as temporary, and pretend we have an
				// inaccessible DB.
				support.log_event(
					.Warn,
					LOG_TARGET_DATABASE,
					"Offline database operation failed",
					{"code", i64(primary_code)},
					{"action", support.Str(action)},
					{"error", e.message},
				)
			}
		case Database_Error_Io:
			// We failed to delete the database file.
			support.log_event(
				.Error,
				LOG_TARGET_DATABASE,
				"Offline database operation failed",
				{"code", i64(e.code)},
				{"action", support.Str(action)},
				{"error", e.message},
			)
		case Database_Error_Failed:
			support.log_event(
				.Error,
				LOG_TARGET_DATABASE,
				"Offline database operation failed",
				{"action", support.Str(action)},
				{"error", string(e)},
			)
		case Database_Error_Invalid_Argument:
			support.log_event(
				.Error,
				LOG_TARGET_DATABASE,
				"Offline database operation failed",
				{"action", support.Str(action)},
			)
		case Database_Error_Region_Not_Found:
		}
	}

	// Handles `err`, if any (see `offline_database_handle_error`), and passes
	// it on.
	@(private)
	offline_database_report :: proc(self: ^Offline_Database, err: Database_Error, action: string) -> Database_Error {
		if err != nil {
			offline_database_handle_error(self, err, action)
		}
		return err
	}

	@(private)
	offline_database_remove_existing :: proc(self: ^Offline_Database) -> Database_Error {
		support.log_event(.Warn, LOG_TARGET_DATABASE, "Removing existing incompatible offline database")

		offline_database_discard_pending_accessed(self)
		self.current_ambient_cache_size = nil
		filename := self.path
		if db, open := &self.db.?; open {
			// SQLite's name goes with the connection.
			filename = strings.clone(rusqlite.connection_path(db) or_else "", context.temp_allocator)
		}
		offline_database_close(self)

		if filename != "" {
			delete_file(filename) or_return
		}
		return nil
	}

	@(private)
	offline_database_check_flags :: proc(self: ^Offline_Database) -> Database_Error {
		if self.read_only {
			return Database_Error_Failed("Cannot modify database in read-only mode")
		}
		return nil
	}

	// The connection, which opens the database if it isn't open. Borrowed:
	// valid until the database closes or moves.
	@(private)
	offline_database_db :: proc(self: ^Offline_Database) -> (conn: ^rusqlite.Connection, err: Database_Error) {
		if self.db == nil {
			offline_database_initialize(self) or_return
		}
		db, ok := &self.db.?
		if !ok {
			return nil, Database_Error_Failed("Database not initialized")
		}
		return db, nil
	}

	// Runs `sql`, a statement that returns no rows, with `params` bound;
	// returns the number of rows changed.
	@(private)
	offline_database_execute :: proc(
		self: ^Offline_Database,
		sql: string,
		params: ..rusqlite.To_Sql,
	) -> (
		changed: u64,
		err: Database_Error,
	) {
		conn := offline_database_db(self) or_return
		stmt, prepare_err := rusqlite.connection_prepare_cached(conn, sql)
		database_error_from_error(prepare_err) or_return
		defer rusqlite.cached_statement_destroy(&stmt)
		rows_changed, execute_err := rusqlite.statement_execute(&stmt, ..params)
		database_error_from_error(execute_err) or_return
		return u64(rows_changed), nil
	}

	// Runs `sql` with `params` bound and steps once: `f` reads the row, and
	// `ok` is false when there is none. `f` returns memory from the
	// `allocator` it is given, which is this proc's.
	@(private)
	offline_database_query_row :: proc(
		self: ^Offline_Database,
		sql: string,
		f: proc(row: ^rusqlite.Row, allocator: runtime.Allocator) -> (value: $T, err: Database_Error),
		params: ..rusqlite.To_Sql,
		allocator := context.allocator,
	) -> (
		value: T,
		ok: bool,
		err: Database_Error,
	) {
		conn := offline_database_db(self) or_return
		stmt, prepare_err := rusqlite.connection_prepare_cached(conn, sql)
		database_error_from_error(prepare_err) or_return
		defer rusqlite.cached_statement_destroy(&stmt)
		rows, query_err := rusqlite.statement_query(&stmt, ..params)
		database_error_from_error(query_err) or_return
		defer rusqlite.rows_destroy(&rows)
		row, next_err := rusqlite.rows_next(&rows)
		database_error_from_error(next_err) or_return
		if row == nil {
			return {}, false, nil
		}
		value = f(row, allocator) or_return
		return value, true, nil
	}

	// The row's column `index`. A string is from `allocator`.
	@(private)
	offline_database_row_get :: proc(
		row: ^rusqlite.Row,
		$T: typeid,
		index: int,
		allocator := context.allocator,
	) -> (
		value: T,
		err: Database_Error,
	) {
		column, get_err := rusqlite.row_get(row, T, index, allocator)
		return column, database_error_from_error(get_err)
	}

	// The row id of the last statement's insert.
	@(private)
	offline_database_last_insert_row_id :: proc(self: ^Offline_Database) -> (id: i64, err: Database_Error) {
		conn := offline_database_db(self) or_return
		return rusqlite.connection_last_insert_rowid(conn), nil
	}

	// Begins a transaction. End it with `offline_database_end`.
	@(private)
	offline_database_begin :: proc(self: ^Offline_Database, begin: Begin) -> Database_Error {
		conn := offline_database_db(self) or_return
		return database_error_from_error(exec(conn, begin_sql(begin)))
	}

	// Ends the transaction, whose change ended with `err`: commits it after a
	// change that succeeded, and rolls back one that failed. Returns `err`, or
	// the commit's error.
	@(private, require_results)
	offline_database_end :: proc(self: ^Offline_Database, err: Database_Error) -> Database_Error {
		if err != nil {
			// The change's error is the one to report, not a failed rollback's.
			if db, open := &self.db.?; open {
				_ = exec(db, "ROLLBACK TRANSACTION")
			}
			return err
		}
		conn := offline_database_db(self) or_return
		return database_error_from_error(exec(conn, "COMMIT TRANSACTION"))
	}

	@(private)
	offline_database_pragma_i64 :: proc(self: ^Offline_Database, sql: string) -> (value: i64, err: Database_Error) {
		// No row reads as 0.
		value, _ = offline_database_query_row(
			self,
			sql,
			proc(row: ^rusqlite.Row, allocator: runtime.Allocator) -> (value: i64, err: Database_Error) {
				return offline_database_row_get(row, i64, 0, allocator)
			},
		) or_return
		return value, nil
	}

	@(private)
	offline_database_pack :: proc(self: ^Offline_Database) -> Database_Error {
		pack :: proc(self: ^Offline_Database) -> Database_Error {
			if self.db == nil {
				offline_database_initialize(self) or_return
			}
			return offline_database_vacuum(self)
		}
		return offline_database_report(self, pack(self), "pack storage")
	}

	// Deletes the database file and starts an empty one. Returns the error,
	// if any.
	@(private)
	offline_database_reset_database :: proc(self: ^Offline_Database) -> Database_Error {
		reset :: proc(self: ^Offline_Database) -> Database_Error {
			offline_database_check_flags(self) or_return
			offline_database_remove_existing(self) or_return
			return offline_database_initialize(self)
		}
		return offline_database_report(self, reset(self), "reset database")
	}

	// How a transaction takes its locks.
	@(private)
	Begin :: enum {
		Deferred,
		Immediate,
	}

	@(private = "file")
	begin_sql :: proc(self: Begin) -> string {
		return "BEGIN IMMEDIATE TRANSACTION" if self == .Immediate else "BEGIN DEFERRED TRANSACTION"
	}

	// Runs every statement of `sql` to completion, as `sqlite3_exec` does.
	// rusqlite's `connection_execute_batch` steps each statement only once,
	// which leaves e.g. `PRAGMA incremental_vacuum` after freeing one page.
	@(private)
	exec :: proc(conn: ^rusqlite.Connection, sql: string) -> rusqlite.Error {
		batch := rusqlite.Batch {
			conn = conn,
			sql  = sql,
		}
		for {
			stmt, ok := rusqlite.batch_next(&batch) or_return
			if !ok {
				break
			}
			defer rusqlite.statement_destroy(&stmt)
			rows := rusqlite.statement_raw_query(&stmt)
			defer rusqlite.rows_destroy(&rows)
			for (rusqlite.rows_next(&rows) or_return) != nil {}
		}
		return nil
	}

	// A table of copies.
	@(private)
	Offline_Database_Table :: enum {
		Tiles,
		Resources,
	}

	@(private)
	offline_database_table_name :: proc(self: Offline_Database_Table) -> string {
		return "tiles" if self == .Tiles else "resources"
	}

	// The table that links the copies to the regions that hold them, and
	// its column for a copy's id.
	@(private)
	offline_database_table_regions :: proc(self: Offline_Database_Table) -> (table: string, id: string) {
		if self == .Tiles {
			return "region_tiles", "tile_id"
		}
		return "region_resources", "resource_id"
	}

	// The size of a row of `tiles`, as `TILES_SIZE_INDEX` indexes it.
	@(private = "file")
	TILES_SIZE_EXPR :: "IFNULL(LENGTH(data), 0) + LENGTH(url_template)"

	// The size of a row of `resources`, as `RESOURCES_SIZE_INDEX` indexes it.
	@(private = "file")
	RESOURCES_SIZE_EXPR :: "IFNULL(LENGTH(data), 0) + LENGTH(url)"

	// Name of the expression index that `AMBIENT_CACHE_SIZE_SQL` sums for
	// `tiles`. Bump the version suffix whenever the expression changes so
	// `offline_database_ensure_size_indexes` drops earlier versions and creates
	// the new one.
	@(private)
	TILES_SIZE_INDEX :: "tiles_size_1"
	// Name of the expression index that `AMBIENT_CACHE_SIZE_SQL` sums for
	// `resources`.
	@(private)
	RESOURCES_SIZE_INDEX :: "resources_size_1"

	@(private)
	CREATE_TILES_SIZE_INDEX_SQL :: "CREATE INDEX IF NOT EXISTS tiles_size_1 ON tiles (" + TILES_SIZE_EXPR + ")"
	@(private)
	CREATE_RESOURCES_SIZE_INDEX_SQL ::
		"CREATE INDEX IF NOT EXISTS resources_size_1 ON resources (" + RESOURCES_SIZE_EXPR + ")"

	// Approximate size of the ambient cache's copies: each row's stored payload
	// and key length plus 32 bytes for the remaining metadata columns.
	//
	// The indexed expressions exclude mutable caching-metadata columns
	// (`accessed`, `expires`, `must_revalidate`), so cache hits, 304 renewals, and
	// invalidations do not write to the size indexes. The 32-byte per-row
	// allowance stays below SQLite's minimum on-disk footprint per row so the sum
	// never exceeds the database's in-use page bytes.
	@(private)
	AMBIENT_CACHE_SIZE_SQL ::
		"SELECT SUM(size) FROM ( " +
		"SELECT SUM(" +
		TILES_SIZE_EXPR +
		" + 32) AS size " +
		"FROM tiles " +
		"LEFT JOIN region_tiles ON tile_id = tiles.id " +
		"WHERE tile_id IS NULL " +
		"UNION ALL " +
		"SELECT SUM(" +
		RESOURCES_SIZE_EXPR +
		" + 32) AS size " +
		"FROM resources " +
		"LEFT JOIN region_resources ON resource_id = resources.id " +
		"WHERE resource_id IS NULL " +
		")"

	// Where the database stores a resource's copy: a tile by its
	// `Resource_Tile_Key` in `tiles`, whose `url_template` column holds the key's
	// template, and another resource by its cache key in `resources`. The schema
	// has no column for the key's format.
	//
	// It holds no allocator: `offline_database_stored_of` and `_destroy` take it.
	@(private)
	Offline_Database_Stored :: union #no_nil {
		Resource_Tile_Key,
		Offline_Database_Stored_Resource,
	}

	@(private)
	Offline_Database_Stored_Resource :: struct {
		url:  string, // Owned.
		kind: i32,
	}

	// Borrows `resource`, whose template a tile's key holds. Returns memory from
	// `allocator`; free it with `offline_database_stored_destroy`.
	@(private, require_results)
	offline_database_stored_of :: proc(
		resource: ^Resource,
		allocator := context.allocator,
	) -> Offline_Database_Stored {
		if tile, ok := resource_tile_key(resource); ok {
			return tile
		}
		return Offline_Database_Stored_Resource{url = resource_url(resource, allocator), kind = i32(resource.kind)}
	}

	// The cache key came from `allocator`.
	@(private)
	offline_database_stored_destroy :: proc(self: ^Offline_Database_Stored, allocator := context.allocator) {
		switch s in self {
		case Resource_Tile_Key:
		case Offline_Database_Stored_Resource:
			delete(s.url, allocator)
		}
		self^ = Resource_Tile_Key{}
	}

	@(private)
	offline_database_stored_is_tile :: proc(self: ^Offline_Database_Stored) -> bool {
		_, ok := self.(Resource_Tile_Key)
		return ok
	}
}

// What only tests call.
when HAS_CACHE_DATABASE && ODIN_TEST {
	// The database at `path`, which it creates or migrates to the current
	// schema. A database it can't open, it opens again at its next use. Returns
	// memory from `allocator`; free it with `offline_database_destroy`.
	@(private, require_results)
	offline_database_make :: proc(path: string, allocator := context.allocator) -> Offline_Database {
		return offline_database_open(path, false, allocator)
	}

	// Copies `path`.
	@(private)
	offline_database_change_path :: proc(self: ^Offline_Database, path: string) {
		support.log_event(.Info, LOG_TARGET_DATABASE, "Changing the database path.")
		offline_database_cleanup(self)
		previous := self.path
		self.path = strings.clone(path, self.allocator)
		delete(previous, self.allocator)
		if err := offline_database_initialize(self); err != nil {
			offline_database_handle_error(self, err, "open database")
		}
	}

	@(private)
	offline_database_run_pack_database_automatically :: proc(self: ^Offline_Database, autopack: bool) {
		self.autopack = autopack
	}

	@(private)
	offline_database_reopen_database_read_only :: proc(self: ^Offline_Database, read_only: bool) {
		if self.read_only == read_only {
			return
		}
		offline_database_cleanup(self)
		self.read_only = read_only
		if err := offline_database_initialize(self); err != nil {
			offline_database_handle_error(self, err, "reopen database read-only")
		}
	}
}
