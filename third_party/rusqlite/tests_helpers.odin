#+test
package mln_third_party_rusqlite

// Support for this package's tests: fixtures, a schema, error text and
// statement accounting.

import "core:os"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import "mln:sys/sqlite3"

// The engine's SQLite fixtures.
@(private)
testing_fixture :: proc(rel: string) -> string {
	return testkit.crate_file(
		"crates/core/engine",
		strings.concatenate({"testdata/test/fixtures/", rel}, context.temp_allocator),
	)
}

// `name` in the directory `dir`, in temp memory.
@(private)
testing_join :: proc(dir, name: string) -> string {
	path, _ := os.join_path({dir, name}, context.temp_allocator)
	return path
}

// Copies the fixture `rel` to `dir/name`, for a test that writes to it.
@(private)
testing_copy_fixture :: proc(t: ^testing.T, rel: string, dir: string, name: string) -> string {
	path := testing_join(dir, name)
	err := os.copy_file(path, testing_fixture(rel))
	testing.expectf(t, err == nil, "copy %s: %v", rel, os.error_string(err))
	return path
}

// The text of `err`, in temp memory.
@(private)
testing_error_text :: proc(err: Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	error_format(&b, err)
	return strings.to_string(b)
}

// The connection's unfinalized statements, cached ones included.
@(private)
testing_live_statements :: proc(conn: ^Connection) -> int {
	n := 0
	for s := sqlite3.next_stmt(conn.db, nil); s != nil; s = sqlite3.next_stmt(conn.db, s) {
		n += 1
	}
	return n
}

// The connection's statements that hold a read or write open: stepped but
// neither finished nor reset.
@(private)
testing_busy_statements :: proc(conn: ^Connection) -> int {
	n := 0
	for s := sqlite3.next_stmt(conn.db, nil); s != nil; s = sqlite3.next_stmt(conn.db, s) {
		if sqlite3.stmt_busy(s) != 0 {
			n += 1
		}
	}
	return n
}

// The extended result code of an `Error_Sqlite_Failure`, else OK.
@(private)
testing_code :: proc(err: Error) -> sqlite3.Result {
	return error_sqlite_extended_error_code(err) or_else .OK
}

// A table of every column type the engine stores.
@(private)
TESTING_SCHEMA :: `CREATE TABLE t (
  id INTEGER PRIMARY KEY,
  i INTEGER,
  r REAL,
  s TEXT,
  b BLOB,
  u TEXT UNIQUE
);`

// The first column of the only row of `sql`, as `T`.
@(private)
testing_one :: proc(conn: ^Connection, $T: typeid, sql: string, params: ..To_Sql) -> (value: T, err: Error) {
	stmt := connection_prepare(conn, sql) or_return
	defer statement_destroy(&stmt)
	rows := statement_query(&stmt, ..params) or_return
	defer rows_destroy(&rows)
	row := rows_get_expected_row(&rows) or_return
	return row_get(row, T, 0, context.temp_allocator)
}
