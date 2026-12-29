package mln_sys_sqlite3

import "core:c"

foreign import lib "system:sqlite3"

// Readies the library: "", or why the system has none. A program links it, so
// this can't fail.
// lint: static-getter (other systems have work to do here)
@(require_results)
load :: proc() -> (problem: string) {
	return ""
}

@(default_calling_convention = "c", link_prefix = "sqlite3_")
foreign lib {
	libversion :: proc() -> cstring ---
	libversion_number :: proc() -> c.int ---
	// 0 when the library was built without mutexes.
	threadsafe :: proc() -> c.int ---
	// In single-thread mode (`SQLITE_CONFIG_SINGLETHREAD`) this returns the
	// non-null sentinel 8 instead of a mutex.
	mutex_alloc :: proc(kind: c.int) -> ^Mutex ---
	mutex_free :: proc(mutex: ^Mutex) ---
	// The static English text of a result code; NULL for none.
	errstr :: proc(code: Result) -> cstring ---

	open_v2 :: proc(filename: cstring, db: ^^Sqlite, flags: Open_Flags, vfs: cstring) -> Result ---
	// Fails with BUSY, leaving the connection open, while a statement of the
	// connection is not finalized.
	close :: proc(db: ^Sqlite) -> Result ---
	extended_result_codes :: proc(db: ^Sqlite, onoff: c.int) -> Result ---
	busy_timeout :: proc(db: ^Sqlite, ms: c.int) -> Result ---
	// The last call's result code; extended once extended result codes are on.
	errcode :: proc(db: ^Sqlite) -> Result ---
	// The last failure's message, valid until the next call on `db`.
	errmsg :: proc(db: ^Sqlite) -> cstring ---
	changes :: proc(db: ^Sqlite) -> c.int ---
	last_insert_rowid :: proc(db: ^Sqlite) -> i64 ---
	get_autocommit :: proc(db: ^Sqlite) -> c.int ---
	// "" for a temporary or in-memory database; NULL for no such schema.
	db_filename :: proc(db: ^Sqlite, db_name: cstring) -> cstring ---
	// The statement after `stmt` (the first one for NULL) among the
	// connection's unfinalized statements; NULL at the end.
	next_stmt :: proc(db: ^Sqlite, stmt: ^Stmt) -> ^Stmt ---

	// `sql` need not end in NUL when `n_byte` gives its length, but must not
	// be NULL, even for no bytes (that is MISUSE). `stmt` is NULL when the
	// text holds no statement.
	prepare_v3 :: proc(db: ^Sqlite, sql: [^]u8, n_byte: c.int, flags: Prepare_Flags, stmt: ^^Stmt, tail: ^[^]u8) -> Result ---
	finalize :: proc(stmt: ^Stmt) -> Result ---
	// Returns the error of the statement's last step, if it failed.
	reset :: proc(stmt: ^Stmt) -> Result ---
	// Never call with NULL.
	clear_bindings :: proc(stmt: ^Stmt) -> Result ---
	step :: proc(stmt: ^Stmt) -> Result ---
	// Nonzero while the statement has stepped but not finished or reset.
	stmt_busy :: proc(stmt: ^Stmt) -> c.int ---

	bind_parameter_count :: proc(stmt: ^Stmt) -> c.int ---
	bind_null :: proc(stmt: ^Stmt, index: c.int) -> Result ---
	bind_int64 :: proc(stmt: ^Stmt, index: c.int, value: i64) -> Result ---
	bind_double :: proc(stmt: ^Stmt, index: c.int, value: f64) -> Result ---
	// A NULL `data` binds NULL, whatever `n`.
	bind_text64 :: proc(stmt: ^Stmt, index: c.int, data: [^]u8, n: u64, destructor: Destructor, encoding: u8) -> Result ---
	// A NULL `data` binds NULL, whatever `n`.
	bind_blob64 :: proc(stmt: ^Stmt, index: c.int, data: rawptr, n: u64, destructor: Destructor) -> Result ---
	bind_zeroblob :: proc(stmt: ^Stmt, index: c.int, n: c.int) -> Result ---

	column_count :: proc(stmt: ^Stmt) -> c.int ---
	column_name :: proc(stmt: ^Stmt, index: c.int) -> cstring ---
	column_type :: proc(stmt: ^Stmt, index: c.int) -> Datatype ---
	column_int64 :: proc(stmt: ^Stmt, index: c.int) -> i64 ---
	column_double :: proc(stmt: ^Stmt, index: c.int) -> f64 ---
	// NULL for a zero-length blob.
	column_blob :: proc(stmt: ^Stmt, index: c.int) -> rawptr ---
	column_text :: proc(stmt: ^Stmt, index: c.int) -> [^]u8 ---
	// Call after `column_blob` or `column_text`, which may convert the value.
	column_bytes :: proc(stmt: ^Stmt, index: c.int) -> c.int ---
}
