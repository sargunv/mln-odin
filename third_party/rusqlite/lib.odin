// Package rusqlite runs SQL on a SQLite database (`sys/sqlite3`), as the
// rusqlite crate 0.40.2 does (MIT). Calls go through a `Connection` and the
// `Statement`s it prepares; fallible procedures return an `Error` union last,
// nil for success.
//
// A statement, its rows and their row borrow the connection and must be
// destroyed, row, rows and statement in that order, before it is (or moved);
// text and blobs read from a row are valid until the rows step again.
package mln_third_party_rusqlite

import "base:runtime"
import "core:strings"

import "mln:sys/sqlite3"

// How `connection_open_with_flags` opens a database, as SQLite's own flags.
Open_Flags :: sqlite3.Open_Flags

@(private)
Prep_Flags :: sqlite3.Prepare_Flags

// The flags that `connection_open` opens a database with.
OPEN_FLAGS_DEFAULT :: Open_Flags{.Read_Write, .Create, .No_Mutex, .URI}

// The name of a connection's main database.
MAIN_DB :: cstring("main")

// The statements a connection keeps prepared.
STATEMENT_CACHE_DEFAULT_CAPACITY :: 16

// A connection to a SQLite database, with a cache of prepared statements. Not
// safe to use from two threads at once (it is opened without SQLite's own
// mutex, as `OPEN_FLAGS_DEFAULT` says); its owner serializes access. Crosses
// threads. Destroy it with `connection_destroy`.
Connection :: struct {
	db:        ^sqlite3.Sqlite, // Owned; nil once closed. Cell: single-thread
	cache:     Statement_Cache, // Cell: single-thread
	allocator: runtime.Allocator, // holds the cache's keys
}

// Opens the database at `path` with `OPEN_FLAGS_DEFAULT`. See
// `connection_open_with_flags`.
connection_open :: proc(path: string, allocator := context.allocator) -> (conn: Connection, err: Error) {
	return connection_open_with_flags(path, OPEN_FLAGS_DEFAULT, allocator)
}

// Opens the database at `path` (a file, ":memory:", or with `.URI` a `file:`
// URI) with extended result codes and a 5-second busy timeout. Fails with
// `Error_Nul_Error` if `path` holds a NUL, `Error_Sqlite_Single_Threaded_Mode`
// if SQLite can't be used from several threads, and otherwise with SQLite's
// failure, whose message ends in the path when SQLite can't open the file.
// `allocator` holds the statement cache's keys; free with
// `connection_destroy`.
connection_open_with_flags :: proc(
	path: string,
	flags: Open_Flags,
	allocator := context.allocator,
) -> (
	conn: Connection,
	err: Error,
) {
	c_path := path_to_cstring(path, allocator) or_return
	defer delete(c_path, allocator)
	db := open_sqlite(c_path, path, flags) or_return
	return Connection{db = db, allocator = allocator}, nil
}

// Finalizes the cached statements and closes the connection. Destroy every
// statement first: SQLite won't close a connection with live statements, and
// the connection then stays open.
connection_destroy :: proc(conn: ^Connection) {
	if conn.db == nil {
		return
	}
	statement_cache_flush(&conn.cache, conn.allocator)
	connection_close(conn)
	conn^ = {}
}

// Runs each statement of `sql`, which takes no parameters, stepping it once: a
// statement with rows runs only to its first row (PRAGMA incremental_vacuum
// frees one page). Fails at the first failing statement.
connection_execute_batch :: proc(conn: ^Connection, sql: string) -> Error {
	sql := sql
	for len(sql) > 0 {
		stmt, tail := connection_prepare_first(conn, sql, {}) or_return
		defer statement_destroy(&stmt)
		if stmt.stmt.ptr != nil {
			statement_step(&stmt) or_return
		}
		if tail == 0 || tail >= len(sql) {
			break
		}
		sql = sql[tail:]
	}
	return nil
}

// The path of the main database's file; "" for a temporary or in-memory one.
// Result borrows the connection.
connection_path :: proc(conn: ^Connection) -> (path: string, ok: bool) {
	return db_filename(conn.db, MAIN_DB)
}

// The row id of the last successful INSERT on the connection.
connection_last_insert_rowid :: proc(conn: ^Connection) -> i64 {
	return sqlite3.last_insert_rowid(conn.db)
}

// Runs `sql`, one statement, with `params` bound, and gives `f` its first
// row; then finalizes the statement. Fails with `Error_Query_Returned_No_Rows`
// without rows, and with `f`'s error.
connection_query_row :: proc(
	conn: ^Connection,
	sql: string,
	f: proc(row: ^Row) -> ($T, Error),
	params: ..To_Sql,
) -> (
	value: T,
	err: Error,
) {
	stmt := connection_prepare(conn, sql) or_return
	defer statement_destroy(&stmt)
	rows := statement_query(&stmt, ..params) or_return
	defer rows_destroy(&rows)
	row := rows_get_expected_row(&rows) or_return
	return f(row)
}

// Prepares `sql`, which must hold one statement (a statement of no SQL, for
// text of only whitespace and comments, runs as a misuse). Fails with
// `Error_Multiple_Statement` when another statement follows. Destroy the
// statement with `statement_destroy`.
connection_prepare :: proc(conn: ^Connection, sql: string) -> (stmt: Statement, err: Error) {
	return connection_prepare_with_flags(conn, sql, {})
}

@(private)
connection_prepare_with_flags :: proc(
	conn: ^Connection,
	sql: string,
	flags: Prep_Flags,
) -> (
	stmt: Statement,
	err: Error,
) {
	tail: int
	stmt, tail = connection_prepare_first(conn, sql, flags) or_return
	if tail != 0 {
		next, next_err := connection_prepare(conn, sql[tail:])
		more := next.stmt.ptr != nil
		statement_destroy(&next)
		if next_err != nil || more {
			statement_destroy(&stmt)
			return {}, next_err if next_err != nil else Error_Multiple_Statement{}
		}
	}
	return stmt, nil
}

// The rows that the last INSERT, UPDATE or DELETE changed.
connection_changes :: proc(conn: ^Connection) -> u64 {
	return u64(sqlite3.changes(conn.db))
}

// Whether the connection is outside a transaction.
connection_is_autocommit :: proc(conn: ^Connection) -> bool {
	return sqlite3.get_autocommit(conn.db) != 0
}

// The statements of a text, prepared one at a time.
Batch :: struct {
	conn: ^Connection, // Borrowed: valid until the batch's last statement is destroyed.
	sql:  string, // Borrowed: valid until the batch's last statement is destroyed.
	tail: int,
}

// Prepares the batch's next statement, skipping text without one: the
// statement, which the caller destroys, and true; false after the last.
batch_next :: proc(batch: ^Batch) -> (stmt: Statement, ok: bool, err: Error) {
	for batch.tail < len(batch.sql) {
		sql := batch.sql[batch.tail:]
		next, tail := connection_prepare_first(batch.conn, sql, {}) or_return
		if tail == 0 {
			batch.tail = len(batch.sql)
		} else {
			batch.tail += tail
		}
		if next.stmt.ptr != nil {
			return next, true, nil
		}
	}
	return {}, false, nil
}

// `p` as a C string from `allocator`, or the position of its first NUL.
@(private = "file")
path_to_cstring :: proc(p: string, allocator: runtime.Allocator) -> (c_path: cstring, err: Error) {
	if i := strings.index_byte(p, 0); i >= 0 {
		return nil, Error_Nul_Error(i)
	}
	return strings.clone_to_cstring(p, allocator), nil
}
