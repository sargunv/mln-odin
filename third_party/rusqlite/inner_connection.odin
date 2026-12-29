package mln_third_party_rusqlite

import "core:c"
import "core:strings"

import "mln:support"
import "mln:sys/sqlite3"

// Opens the database at `c_path` (`path` is its text, for messages): extended
// result codes on, and a 5-second busy timeout.
@(private)
open_sqlite :: proc(c_path: cstring, path: string, flags: Open_Flags) -> (db: ^sqlite3.Sqlite, err: Error) {
	if problem := sqlite3.load(); problem != "" {
		return nil, Error_Sqlite_Failure {
			.CANTOPEN,
			strings.concatenate({"no SQLite library: ", problem}, context.temp_allocator),
		}
	}
	ensure_safe_sqlite_threading_mode() or_return
	flags := flags

	// Turn on extended result codes before opening, for a better diagnostic
	// if the open fails.
	exrescode := version_number() >= sqlite3.EXRESCODE_VERSION_NUMBER
	if exrescode {
		flags += {.ExResCode}
	}
	if r := sqlite3.open_v2(c_path, &db, flags, nil); r != .OK {
		lossy_path := support.string_from_utf8_lossy(transmute([]u8)path, context.temp_allocator)
		if db == nil {
			return nil, Error_Sqlite_Failure{r, strings.clone(lossy_path, context.temp_allocator)}
		}
		failure := failure_from_handle(db, r)
		sqlite3.close(db)
		if message, ok := failure.message.?; ok && sqlite3.primary(failure.code) == .CANTOPEN {
			failure.message = strings.concatenate({message, ": ", lossy_path}, context.temp_allocator)
		}
		return nil, failure
	}
	// Attempt to turn on extended result codes; don't fail if we can't.
	if !exrescode {
		sqlite3.extended_result_codes(db, 1)
	}
	if err = decode_result(db, sqlite3.busy_timeout(db, 5000)); err != nil {
		sqlite3.close(db)
		return nil, err
	}
	return db, nil
}

// Closes the connection; fails with BUSY, leaving it open, while one of its
// statements is not finalized.
@(private)
connection_close :: proc(conn: ^Connection) -> Error {
	if conn.db == nil {
		return nil
	}
	decode_result(conn.db, sqlite3.close(conn.db)) or_return
	conn.db = nil
	return nil
}

// Prepares the first statement of `sql`: the statement (whose handle is nil
// when `sql` holds only whitespace or comments) and the offset of the text
// after it, 0 when nothing follows.
@(private)
connection_prepare_first :: proc(
	conn: ^Connection,
	sql: string,
	flags: Prep_Flags,
) -> (
	stmt: Statement,
	tail: int,
	err: Error,
) {
	if len(sql) > int(max(c.int)) {
		return {}, 0, Error_Sqlite_Failure{.TOOBIG, nil}
	}
	// SQLite rejects a NULL text, which an empty Odin string may have.
	c_sql := raw_data(sql) if len(sql) > 0 else raw_data(empty_c_string[:])
	c_stmt: ^sqlite3.Stmt
	c_tail: [^]u8
	r := sqlite3.prepare_v3(conn.db, c_sql, c.int(len(sql)), flags, &c_stmt, &c_tail)
	// If there is an error, `c_stmt` is NULL.
	if r != .OK {
		return {}, 0, failure_from_handle(conn.db, r)
	}
	// If the text holds no SQL (it is empty or a comment), `c_stmt` is NULL.
	if c_tail != nil {
		n := int(uintptr(c_tail)) - int(uintptr(c_sql))
		if n > 0 && n < len(sql) {
			tail = n
		}
	}
	return Statement{conn, Raw_Statement{ptr = c_stmt}}, tail, nil
}

// A NUL byte that outlives every statement, for empty text.
@(private, rodata)
empty_c_string := [1]u8{0}

// Fails unless SQLite is built and configured for use from several threads:
// in single-thread mode, `sqlite3_mutex_alloc` returns the sentinel 8.
@(private = "file")
ensure_safe_sqlite_threading_mode :: proc() -> Error {
	if sqlite3.threadsafe() == 0 {
		return Error_Sqlite_Single_Threaded_Mode{}
	}
	SQLITE_SINGLETHREADED_MUTEX_MAGIC :: 8
	mutex_ptr := sqlite3.mutex_alloc(sqlite3.MUTEX_FAST)
	is_singlethreaded := uintptr(mutex_ptr) == SQLITE_SINGLETHREADED_MUTEX_MAGIC
	sqlite3.mutex_free(mutex_ptr)
	if is_singlethreaded {
		return Error_Sqlite_Single_Threaded_Mode{}
	}
	return nil
}

// The file of the connection's database `db_name`: `ok` is false for no such
// database or a name that isn't UTF-8, and the path is "" for a temporary or
// in-memory one. Result borrows the connection until it closes or detaches the
// database.
@(private)
db_filename :: proc(ptr: ^sqlite3.Sqlite, db_name: cstring) -> (path: string, ok: bool) {
	filename := sqlite3.db_filename(ptr, db_name)
	if filename == nil {
		return
	}
	s := string(filename)
	if _, valid := support.utf8_validate(transmute([]u8)s); !valid {
		return
	}
	return s, true
}
