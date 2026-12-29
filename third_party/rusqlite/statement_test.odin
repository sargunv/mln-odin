#+test
#+private file
package mln_third_party_rusqlite

// Tests of statement.odin and row.odin's rows: binding, execution, and
// finalization on every path.

import "core:testing"

import "mln:support/testkit"
import "mln:sys/sqlite3"

open_with_table :: proc(t: ^testing.T) -> Connection {
	conn, err := connection_open(":memory:")
	testing.expect_value(t, err, nil)
	testing.expect_value(t, connection_execute_batch(&conn, TESTING_SCHEMA), nil)
	return conn
}

fails_in_f :: proc(row: ^Row) -> (i64, Error) {
	return row_get(row, i64, 7)
}

first :: proc(row: ^Row) -> (i64, Error) {
	return row_get(row, i64, 0)
}

@(test)
port__statement__finalizes_on_every_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	conn := open_with_table(t)
	defer connection_destroy(&conn)

	// Prepared, then destroyed.
	stmt, err := connection_prepare(&conn, "SELECT id FROM t")
	testing.expect_value(t, err, nil)
	testing.expect_value(t, testing_live_statements(&conn), 1)
	statement_destroy(&stmt)
	statement_destroy(&stmt) // idempotent
	testing.expect_value(t, testing_live_statements(&conn), 0)

	// Failed preparations leave nothing behind.
	_, err = connection_prepare(&conn, "SELECT 1; SELECT 2; SELECT 3")
	testing.expect_value(t, err, Error_Multiple_Statement{})
	_, err = connection_prepare(&conn, "SELECT nonesuch FROM t")
	testing.expect_value(t, testing_error_text(err), "no such column: nonesuch")
	_, err = connection_prepare_cached(&conn, "SELECT 1; SELECT 2")
	testing.expect_value(t, err, Error_Multiple_Statement{})
	testing.expect_value(t, testing_live_statements(&conn), 0)

	// Every outcome of a query of one row.
	testing.expect_value(t, connection_execute_batch(&conn, "INSERT INTO t (i) VALUES (5)"), nil)
	v, qerr := connection_query_row(&conn, "SELECT i FROM t", first)
	testing.expect_value(t, qerr, nil)
	testing.expect_value(t, v, 5)
	_, qerr = connection_query_row(&conn, "SELECT i FROM t WHERE i = ?", first, i64(6))
	testing.expect_value(t, qerr, Error_Query_Returned_No_Rows{})
	_, qerr = connection_query_row(&conn, "SELECT i FROM t", fails_in_f)
	testing.expect_value(t, qerr, Error_Invalid_Column_Index(7))
	_, qerr = connection_query_row(&conn, "SELECT i FROM t WHERE i = ?", first)
	testing.expect_value(t, qerr, Error_Invalid_Parameter_Count{0, 1})
	testing.expect_value(t, testing_live_statements(&conn), 0)

	// Execution that fails, with the statement destroyed after.
	insert, _ := connection_prepare(&conn, "INSERT INTO t (u) VALUES (?)")
	_, xerr := statement_execute(&insert, "x")
	testing.expect_value(t, xerr, nil)
	_, xerr = statement_execute(&insert, "x")
	testing.expect_value(t, testing_code(xerr), sqlite3.Result.CONSTRAINT_UNIQUE)
	testing.expect_value(t, testing_busy_statements(&conn), 0) // execution resets
	testing.expect_value(t, statement_finalize(&insert), nil)
	testing.expect(t, insert.stmt.ptr == nil)
	statement_destroy(&insert) // a no-op after finalize
	testing.expect_value(t, testing_live_statements(&conn), 0)

	// Rows: abandoned after one row, run to the end, and failing midway.
	select_all, _ := connection_prepare(&conn, "SELECT u FROM t")
	rows, _ := statement_query(&select_all)
	row, _ := rows_next(&rows)
	testing.expect(t, row != nil)
	testing.expect_value(t, testing_busy_statements(&conn), 1)
	rows_destroy(&rows)
	testing.expect_value(t, testing_busy_statements(&conn), 0)
	rows = statement_query(&select_all) or_else {}
	for {
		r, nerr := rows_next(&rows)
		testing.expect_value(t, nerr, nil)
		if r == nil {
			break
		}
	}
	testing.expect_value(t, testing_busy_statements(&conn), 0) // reset at the end
	r, nerr := rows_next(&rows) // stays at the end, without stepping again
	testing.expect(t, r == nil && nerr == nil)
	rows_destroy(&rows)
	statement_destroy(&select_all)

	overflow, _ := connection_prepare(&conn, "SELECT abs(-9223372036854775807 - 1)")
	rows = statement_query(&overflow) or_else {}
	_, nerr = rows_next(&rows)
	testing.expect_value(t, testing_error_text(nerr), "integer overflow")
	testing.expect_value(t, testing_busy_statements(&conn), 0) // reset after the failure
	rows_destroy(&rows)
	statement_destroy(&overflow)
	testing.expect_value(t, testing_live_statements(&conn), 0)

	// Cached statements stay prepared until the connection goes.
	cached, cerr := connection_prepare_cached(&conn, "SELECT u FROM t")
	testing.expect_value(t, cerr, nil)
	rows = statement_query(&cached) or_else {}
	_, _ = rows_next(&rows)
	rows_destroy(&rows)
	cached_statement_destroy(&cached)
	cached_statement_destroy(&cached) // idempotent
	testing.expect_value(t, testing_live_statements(&conn), 1)
	testing.expect_value(t, testing_busy_statements(&conn), 0)
	statement_cache_flush(&conn.cache, conn.allocator)
	testing.expect_value(t, testing_live_statements(&conn), 0)
	testing.expect_value(t, connection_close(&conn), nil)
}

@(test)
port__statement__checks_the_parameter_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	conn := open_with_table(t)
	defer connection_destroy(&conn)
	stmt, _ := connection_prepare(&conn, "SELECT ?1, ?2")
	defer statement_destroy(&stmt)
	testing.expect_value(t, statement_parameter_count(&stmt), 2)

	_, err := statement_query(&stmt, i64(1))
	testing.expect_value(t, err, Error_Invalid_Parameter_Count{1, 2})
	testing.expect_value(t, testing_error_text(err), "Wrong number of parameters passed to query. Got 1, needed 2")
	_, err = statement_query(&stmt, i64(1), i64(2), i64(3))
	testing.expect_value(t, err, Error_Invalid_Parameter_Count{3, 2})
	_, err = statement_query(&stmt)
	testing.expect_value(t, err, Error_Invalid_Parameter_Count{0, 2})

	numbered, _ := connection_prepare(&conn, "SELECT ?3")
	defer statement_destroy(&numbered)
	testing.expect_value(t, statement_parameter_count(&numbered), 3)
	rows, qerr := statement_query(&numbered, nil, nil, "third")
	testing.expect_value(t, qerr, nil)
	defer rows_destroy(&rows)
	row, _ := rows_next(&rows)
	third, gerr := row_get(row, string, 0)
	testing.expect_value(t, gerr, nil)
	testing.expect_value(t, third, "third")
	delete(third)
}

@(test)
port__statement__execute_counts_changes_and_rejects_rows :: proc(t: ^testing.T) {
	testkit.begin(t)
	conn := open_with_table(t)
	defer connection_destroy(&conn)
	insert, _ := connection_prepare(&conn, "INSERT INTO t (i) VALUES (?1), (?1), (?1)")
	defer statement_destroy(&insert)
	changed, err := statement_execute(&insert, i64(4))
	testing.expect_value(t, err, nil)
	testing.expect_value(t, changed, 3)
	testing.expect_value(t, connection_changes(&conn), 3)
	testing.expect_value(t, connection_last_insert_rowid(&conn), 3)

	update, _ := connection_prepare(&conn, "UPDATE t SET i = i + 1 WHERE i = ?")
	defer statement_destroy(&update)
	changed, err = statement_execute(&update, i64(99))
	testing.expect_value(t, changed, 0)

	// Not an INSERT, UPDATE or DELETE: the last one's count stays.
	create, _ := connection_prepare(&conn, "CREATE TABLE u (a)")
	defer statement_destroy(&create)
	changed, err = statement_execute(&create)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, changed, 0)
	changed, _ = statement_execute(&insert, i64(1))
	ddl, _ := connection_prepare(&conn, "CREATE TABLE v (a)")
	defer statement_destroy(&ddl)
	changed, err = statement_execute(&ddl)
	testing.expect_value(t, changed, 3)

	query, _ := connection_prepare(&conn, "SELECT 1")
	defer statement_destroy(&query)
	_, err = statement_execute(&query)
	testing.expect_value(t, err, Error_Execute_Returned_Results{})
	testing.expect_value(t, testing_error_text(err), "Execute returned results - did you mean to call query?")
	testing.expect_value(t, testing_busy_statements(&conn), 0)
}
