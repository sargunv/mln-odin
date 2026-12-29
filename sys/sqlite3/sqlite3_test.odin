#+test
#+private file
package mln_sys_sqlite3

import "core:strings"
import "core:testing"

import "mln:support/testkit"

@(test)
port__sqlite3__loads_a_thread_safe_system_library :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testing.expect_value(t, load(), "") {return}
	testing.expect(t, libversion_number() >= MIN_VERSION_NUMBER)
	testing.expect(t, threadsafe() != 0)
	testing.expect(t, strings.has_prefix(string(libversion()), "3."))
}

@(test)
port__sqlite3__binds_and_reads_through_the_raw_calls :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testing.expect_value(t, load(), "") {return}
	db: ^Sqlite
	testing.expect_value(t, open_v2(":memory:", &db, {.Read_Write, .Create}, nil), Result.OK)
	defer close(db)
	testing.expect_value(t, extended_result_codes(db, 1), Result.OK)

	sql := "SELECT ?1, ?2, ?3, ?4, ?5; trailing"
	stmt: ^Stmt
	tail: [^]u8
	testing.expect_value(t, prepare_v3(db, raw_data(sql), i32(len(sql)), {}, &stmt, &tail), Result.OK)
	testing.expect_value(t, int(uintptr(tail) - uintptr(raw_data(sql))), len("SELECT ?1, ?2, ?3, ?4, ?5;"))
	testing.expect_value(t, next_stmt(db, nil), stmt)
	testing.expect_value(t, bind_parameter_count(stmt), 5)

	text := "text"
	blob := []u8{1, 2, 3}
	testing.expect_value(t, bind_int64(stmt, 1, -7), Result.OK)
	testing.expect_value(t, bind_double(stmt, 2, 0.5), Result.OK)
	testing.expect_value(t, bind_text64(stmt, 3, raw_data(text), u64(len(text)), TRANSIENT, UTF8), Result.OK)
	testing.expect_value(t, bind_blob64(stmt, 4, raw_data(blob), u64(len(blob)), TRANSIENT), Result.OK)
	testing.expect_value(t, bind_null(stmt, 5), Result.OK)
	testing.expect_value(t, bind_null(stmt, 6), Result.RANGE)

	testing.expect_value(t, step(stmt), Result.ROW)
	testing.expect_value(t, stmt_busy(stmt) != 0, true)
	testing.expect_value(t, column_count(stmt), 5)
	testing.expect_value(t, string(column_name(stmt, 0)), "?1")
	testing.expect_value(t, column_type(stmt, 0), Datatype.INTEGER)
	testing.expect_value(t, column_int64(stmt, 0), -7)
	testing.expect_value(t, column_double(stmt, 1), 0.5)
	p := column_text(stmt, 2)
	testing.expect_value(t, string(p[:column_bytes(stmt, 2)]), "text")
	testing.expect_value(t, column_type(stmt, 3), Datatype.BLOB)
	testing.expect_value(t, column_bytes(stmt, 3), 3)
	testing.expect_value(t, column_type(stmt, 4), Datatype.NULL)
	testing.expect_value(t, step(stmt), Result.DONE)
	testing.expect_value(t, reset(stmt), Result.OK)
	testing.expect_value(t, stmt_busy(stmt), 0)
	testing.expect_value(t, clear_bindings(stmt), Result.OK)
	testing.expect_value(t, finalize(stmt), Result.OK)
	testing.expect(t, next_stmt(db, nil) == nil)
}

@(test)
port__sqlite3__reports_failures_with_extended_codes :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testing.expect_value(t, load(), "") {return}
	db: ^Sqlite
	testing.expect_value(t, open_v2(":memory:", &db, {.Read_Write, .Create}, nil), Result.OK)
	defer close(db)
	testing.expect_value(t, extended_result_codes(db, 1), Result.OK)
	testing.expect_value(t, busy_timeout(db, 0), Result.OK)

	sql := "CREATE TABLE t (x INTEGER UNIQUE); INSERT INTO t VALUES (1)"
	rest := sql
	for len(rest) > 0 {
		stmt: ^Stmt
		tail: [^]u8
		testing.expect_value(t, prepare_v3(db, raw_data(rest), i32(len(rest)), {.Persistent}, &stmt, &tail), Result.OK)
		testing.expect_value(t, step(stmt), Result.DONE)
		testing.expect_value(t, finalize(stmt), Result.OK)
		rest = rest[int(uintptr(tail) - uintptr(raw_data(rest))):]
	}
	testing.expect_value(t, changes(db), 1)
	testing.expect_value(t, last_insert_rowid(db), 1)
	testing.expect_value(t, get_autocommit(db), 1)
	testing.expect_value(t, string(db_filename(db, "main")), "")
	testing.expect(t, db_filename(db, "nonesuch") == nil)

	insert := "INSERT INTO t VALUES (1)"
	stmt: ^Stmt
	testing.expect_value(t, prepare_v3(db, raw_data(insert), i32(len(insert)), {}, &stmt, nil), Result.OK)
	testing.expect_value(t, step(stmt), Result.CONSTRAINT_UNIQUE)
	testing.expect_value(t, errcode(db), Result.CONSTRAINT_UNIQUE)
	testing.expect_value(t, string(errmsg(db)), "UNIQUE constraint failed: t.x")
	testing.expect_value(t, reset(stmt), Result.CONSTRAINT_UNIQUE)
	testing.expect_value(t, finalize(stmt), Result.OK)
	testing.expect_value(t, string(errstr(.BUSY)), "database is locked")
}

@(test)
port__sqlite3__mutexes_exist_in_the_default_threading_mode :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testing.expect_value(t, load(), "") {return}
	m := mutex_alloc(MUTEX_FAST)
	testing.expect(t, m != nil && uintptr(m) != 8)
	mutex_free(m)
}
