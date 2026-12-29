#+test
#+private file
package mln_third_party_rusqlite

// Tests of cache.odin: the per-connection LRU cache of prepared statements.

import "core:fmt"
import "core:testing"

import "mln:support/testkit"
import "mln:sys/sqlite3"

@(test)
port__cache__returns_a_statement_by_its_trimmed_sql :: proc(t: ^testing.T) {
	testkit.begin(t)
	conn, err := connection_open(":memory:")
	testing.expect_value(t, err, nil)
	defer connection_destroy(&conn)

	a, aerr := connection_prepare_cached(&conn, "SELECT ?1")
	testing.expect_value(t, aerr, nil)
	handle := a.stmt.ptr
	// Checked out: asking again prepares another.
	b, berr := connection_prepare_cached(&conn, "SELECT ?1")
	testing.expect_value(t, berr, nil)
	testing.expect(t, b.stmt.ptr != handle)
	testing.expect_value(t, testing_live_statements(&conn), 2)

	rows, _ := statement_query(&a, i64(7))
	rows_destroy(&rows)
	cached_statement_destroy(&a)
	// The second return of the same SQL replaces (finalizes) the first.
	cached_statement_destroy(&b)
	testing.expect_value(t, testing_live_statements(&conn), 1)

	c, cerr := connection_prepare_cached(&conn, " \n\tSELECT ?1\u3000 ")
	testing.expect_value(t, cerr, nil)
	testing.expect_value(t, c.stmt.statement_cache_key, "SELECT ?1")
	testing.expect_value(t, testing_live_statements(&conn), 1)
	// Bindings were cleared on return: the parameter is NULL.
	testing.expect_value(t, sqlite3.bind_parameter_count(c.stmt.ptr), 1)
	rows = statement_raw_query(&c)
	row, _ := rows_next(&rows)
	value, _ := row_get_ref(row, 0)
	testing.expect_value(t, value_ref_data_type(value), Type.Null)
	rows_destroy(&rows)
	cached_statement_destroy(&c)
}

@(test)
port__cache__finalizes_the_least_recently_returned_beyond_its_capacity :: proc(t: ^testing.T) {
	testkit.begin(t)
	conn, err := connection_open(":memory:")
	testing.expect_value(t, err, nil)
	defer connection_destroy(&conn)

	use :: proc(t: ^testing.T, conn: ^Connection, n: int) -> ^sqlite3.Stmt {
		stmt, err := connection_prepare_cached(conn, fmt.tprintf("SELECT %d", n))
		testing.expect_value(t, err, nil)
		handle := stmt.stmt.ptr
		cached_statement_destroy(&stmt)
		return handle
	}
	first := use(t, &conn, 0)
	for n in 1 ..< STATEMENT_CACHE_DEFAULT_CAPACITY {
		use(t, &conn, n)
	}
	testing.expect_value(t, testing_live_statements(&conn), STATEMENT_CACHE_DEFAULT_CAPACITY)
	// Returning statement 0 again makes statement 1 the oldest.
	testing.expect_value(t, use(t, &conn, 0), first)
	use(t, &conn, STATEMENT_CACHE_DEFAULT_CAPACITY)
	testing.expect_value(t, testing_live_statements(&conn), STATEMENT_CACHE_DEFAULT_CAPACITY)
	testing.expect_value(t, use(t, &conn, 0), first)
	for entry in conn.cache.entries {
		testing.expect(t, entry.stmt.statement_cache_key != "SELECT 1")
	}
}

@(test)
port__cache__destroy_resets_a_statement_left_on_a_row :: proc(t: ^testing.T) {
	testkit.begin(t)
	conn, err := connection_open(":memory:")
	testing.expect_value(t, err, nil)
	defer connection_destroy(&conn)
	stmt, _ := connection_prepare_cached(&conn, "SELECT 1 UNION ALL SELECT 2")
	rows, _ := statement_query(&stmt)
	_, _ = rows_next(&rows)
	testing.expect_value(t, testing_busy_statements(&conn), 1)
	// Without `rows_destroy`.
	cached_statement_destroy(&stmt)
	testing.expect_value(t, testing_busy_statements(&conn), 0)
}

@(test)
port__cache__discard_finalizes_instead_of_caching :: proc(t: ^testing.T) {
	testkit.begin(t)
	conn, err := connection_open(":memory:")
	testing.expect_value(t, err, nil)
	defer connection_destroy(&conn)
	stmt, _ := connection_prepare_cached(&conn, "SELECT 1")
	cached_statement_discard(&stmt)
	cached_statement_destroy(&stmt) // a no-op after discard
	testing.expect_value(t, testing_live_statements(&conn), 0)

	// Text without a statement goes through the cache without staying.
	empty, eerr := connection_prepare_cached(&conn, "  ")
	testing.expect_value(t, eerr, nil)
	testing.expect(t, empty.stmt.ptr == nil)
	cached_statement_destroy(&empty)
	testing.expect_value(t, testing_live_statements(&conn), 0)
}
