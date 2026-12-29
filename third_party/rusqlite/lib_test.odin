#+test
#+private file
package mln_third_party_rusqlite

// Tests of lib.odin (connections, batches) against the engine's fixtures and
// fresh databases.

import "core:os"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import "mln:sys/sqlite3"

READ_ONLY :: Open_Flags{.Read_Only, .URI}

user_version :: proc(row: ^Row) -> (i64, Error) {
	return row_get(row, i64, 0)
}

@(test)
port__lib__opens_the_offline_database_fixtures :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		name:    string,
		version: i64,
	}
	for c in ([]Case{{"v2.db", 2}, {"v3.db", 3}, {"v5.db", 5}, {"v999.db", 999}, {"no_auto_vacuum.db", 6}}) {
		path := testing_fixture(strings.concatenate({"offline_database/", c.name}, context.temp_allocator))
		conn, err := connection_open_with_flags(path, READ_ONLY)
		testing.expectf(t, err == nil, "%s: %s", c.name, testing_error_text(err))
		defer connection_destroy(&conn)
		version, verr := connection_query_row(&conn, "PRAGMA user_version", user_version)
		testing.expect_value(t, verr, nil)
		testing.expect_value(t, version, c.version)
		testing.expect(t, strings.has_suffix(connection_path(&conn) or_else "", c.name))
		testing.expect_value(t, testing_live_statements(&conn), 0)
	}

	// v4.db is in WAL mode, which a read-only connection can't open without
	// its -shm file: read a copy.
	dir := testkit.temp_dir(t)
	path := testing_copy_fixture(t, "offline_database/v4.db", dir, "v4.db")
	conn, err := connection_open(path)
	testing.expect_value(t, err, nil)
	defer connection_destroy(&conn)
	version, verr := connection_query_row(&conn, "PRAGMA user_version", user_version)
	testing.expect_value(t, verr, nil)
	testing.expect_value(t, version, 4)
}

@(test)
port__lib__reads_an_mbtiles_fixture :: proc(t: ^testing.T) {
	testkit.begin(t)
	conn, err := connection_open_with_flags(testing_fixture("storage/mbtiles/geography-class-png.mbtiles"), READ_ONLY)
	testing.expect_value(t, err, nil)
	defer connection_destroy(&conn)

	meta, perr := connection_prepare(&conn, "SELECT name, value FROM metadata")
	testing.expect_value(t, perr, nil)
	defer statement_destroy(&meta)
	rows, qerr := statement_query(&meta)
	testing.expect_value(t, qerr, nil)
	defer rows_destroy(&rows)
	names := 0
	for {
		row, nerr := rows_next(&rows)
		testing.expect_value(t, nerr, nil)
		if row == nil {
			break
		}
		name, _ := row_get_ref(row, 0)
		value, _ := row_get_ref(row, 1)
		text, is_text := name.(Value_Ref_Text)
		testing.expect(t, is_text)
		if string(text) == "maxzoom" {
			testing.expect_value(t, string(value.(Value_Ref_Text) or_else nil), "1")
		}
		names += 1
	}
	testing.expect_value(t, names, 8)
	rows_destroy(&rows)

	Zooms :: struct {
		min, max: Maybe(i64),
	}
	zooms, zerr := connection_query_row(
		&conn,
		"SELECT MIN(zoom_level), MAX(zoom_level) FROM tiles",
		proc(row: ^Row) -> (z: Zooms, err: Error) {
			z.min = row_get(row, Maybe(i64), 0) or_return
			z.max = row_get(row, Maybe(i64), 1) or_return
			return
		},
	)
	testing.expect_value(t, zerr, nil)
	testing.expect_value(t, zooms.min.? or_else -1, 0)
	testing.expect_value(t, zooms.max.? or_else -1, 1)

	tile, terr := connection_prepare_cached(
		&conn,
		"SELECT tile_data FROM tiles WHERE zoom_level = ?1 AND tile_column = ?2 AND tile_row = ?3",
	)
	testing.expect_value(t, terr, nil)
	defer cached_statement_destroy(&tile)
	tile_rows, trerr := statement_query(&tile, i64(0), i64(0), i64(0))
	testing.expect_value(t, trerr, nil)
	defer rows_destroy(&tile_rows)
	row, nerr := rows_next(&tile_rows)
	testing.expect_value(t, nerr, nil)
	testing.expect(t, row != nil)
	if row == nil {
		return
	}
	value, _ := row_get_ref(row, 0)
	data, berr := value_ref_as_bytes_or_null(value)
	testing.expect_value(t, berr, nil)
	bytes := data.? or_else nil
	testing.expect_value(t, len(bytes), 21246)
	testing.expect(t, len(bytes) > 4 && string(bytes[1:4]) == "PNG")
}

@(test)
port__lib__reports_corrupt_fixtures_on_their_first_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	immediate, err := connection_open_with_flags(testing_fixture("offline_database/corrupt-immediate.db"), READ_ONLY)
	testing.expect_value(t, err, nil) // SQLite reads nothing until the first statement
	defer connection_destroy(&immediate)
	_, verr := connection_query_row(&immediate, "PRAGMA user_version", user_version)
	primary := sqlite3.primary(testing_code(verr))
	testing.expectf(t, primary == .CORRUPT || primary == .NOTADB, "%v", verr)

	delayed, derr := connection_open_with_flags(testing_fixture("offline_database/corrupt-delayed.db"), READ_ONLY)
	testing.expect_value(t, derr, nil)
	defer connection_destroy(&delayed)
	version, verr2 := connection_query_row(&delayed, "PRAGMA user_version", user_version)
	testing.expect_value(t, verr2, nil)
	testing.expect_value(t, version, 6)
	_, cerr := connection_query_row(&delayed, "SELECT COUNT(*) FROM sqlite_master", user_version)
	testing.expect_value(t, sqlite3.primary(testing_code(cerr)), sqlite3.Result.CORRUPT)
	testing.expect_value(t, testing_error_text(cerr), "database disk image is malformed")
	testing.expect_value(t, testing_live_statements(&delayed), 0)
}

// A transaction as the engine's: commit after success, roll back after a
// failure, keeping the failure.
insert_twice :: proc(conn: ^Connection, url: string) -> (err: Error) {
	connection_execute_batch(conn, "BEGIN IMMEDIATE TRANSACTION") or_return
	defer if err != nil {
		connection_execute_batch(conn, "ROLLBACK TRANSACTION")
	}
	insert, perr := connection_prepare_cached(conn, "INSERT INTO t (u, i) VALUES (?1, ?2)")
	if perr != nil {
		return perr
	}
	defer cached_statement_destroy(&insert)
	statement_execute(&insert, url, i64(1)) or_return
	statement_execute(&insert, url, i64(2)) or_return
	return connection_execute_batch(conn, "COMMIT TRANSACTION")
}

@(test)
port__lib__rolls_back_a_failed_transaction :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	conn, err := connection_open(testing_join(dir, "tx.db"))
	testing.expect_value(t, err, nil)
	defer connection_destroy(&conn)
	testing.expect_value(t, connection_execute_batch(&conn, TESTING_SCHEMA), nil)

	ierr := insert_twice(&conn, "https://a")
	testing.expect_value(t, testing_code(ierr), sqlite3.Result.CONSTRAINT_UNIQUE)
	testing.expect_value(t, testing_error_text(ierr), "UNIQUE constraint failed: t.u")
	testing.expect(t, connection_is_autocommit(&conn))
	count, cerr := testing_one(&conn, i64, "SELECT COUNT(*) FROM t")
	testing.expect_value(t, cerr, nil)
	testing.expect_value(t, count, 0)

	testing.expect_value(
		t,
		connection_execute_batch(
			&conn,
			"BEGIN DEFERRED TRANSACTION; INSERT INTO t (u) VALUES ('b'); COMMIT TRANSACTION",
		),
		nil,
	)
	count, cerr = testing_one(&conn, i64, "SELECT COUNT(*) FROM t")
	testing.expect_value(t, count, 1)
	testing.expect_value(t, connection_last_insert_rowid(&conn), 1)
	testing.expect_value(t, testing_busy_statements(&conn), 0)
}

@(test)
port__lib__execute_batch_steps_each_statement_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	conn, err := connection_open(testing_join(dir, "vacuum.db"))
	testing.expect_value(t, err, nil)
	defer connection_destroy(&conn)
	setup := `PRAGMA auto_vacuum = INCREMENTAL;
CREATE TABLE big (b BLOB);
INSERT INTO big SELECT zeroblob(1000) FROM (WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM n WHERE x < 40) SELECT x FROM n);
DELETE FROM big;
-- a trailing comment`
	testing.expect_value(t, connection_execute_batch(&conn, setup), nil)
	free_before, _ := testing_one(&conn, i64, "PRAGMA freelist_count")
	testing.expect(t, free_before > 2)

	// `PRAGMA incremental_vacuum` frees one page per step.
	testing.expect_value(t, connection_execute_batch(&conn, "PRAGMA incremental_vacuum"), nil)
	free_after_one, _ := testing_one(&conn, i64, "PRAGMA freelist_count")
	testing.expect_value(t, free_after_one, free_before - 1)

	// The engine's `exec`: every statement of a batch to completion.
	batch := Batch {
		conn = &conn,
		sql  = "  ; PRAGMA incremental_vacuum; SELECT 1;",
	}
	statements := 0
	for {
		stmt, ok, berr := batch_next(&batch)
		testing.expect_value(t, berr, nil)
		if !ok {
			break
		}
		statements += 1
		rows := statement_raw_query(&stmt)
		for {
			row, nerr := rows_next(&rows)
			testing.expect_value(t, nerr, nil)
			if row == nil {
				break
			}
		}
		rows_destroy(&rows)
		statement_destroy(&stmt)
	}
	testing.expect_value(t, statements, 2)
	free_after_all, _ := testing_one(&conn, i64, "PRAGMA freelist_count")
	testing.expect_value(t, free_after_all, 0)
	testing.expect_value(t, testing_live_statements(&conn), 0)

	// A failing statement stops the batch.
	berr := connection_execute_batch(&conn, "CREATE TABLE x (a); SELEC 1; CREATE TABLE y (a)")
	testing.expect_value(t, testing_code(berr), sqlite3.Result.ERROR)
	testing.expect_value(t, testing_error_text(berr), `near "SELEC": syntax error`)
	exists, _ := testing_one(&conn, i64, "SELECT COUNT(*) FROM sqlite_master WHERE name IN ('x', 'y')")
	testing.expect_value(t, exists, 1)
	testing.expect_value(t, connection_execute_batch(&conn, ""), nil)
	testing.expect_value(t, testing_live_statements(&conn), 0)
}

@(test)
port__lib__open_failures_carry_rusts_messages :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)

	_, nerr := connection_open("a\x00b.db")
	testing.expect_value(t, nerr, Error_Nul_Error(1))
	testing.expect_value(t, testing_error_text(nerr), "nul byte found in provided data at position: 1")

	missing := testing_join(dir, "missing/x.db")
	_, cerr := connection_open(missing)
	testing.expect_value(t, testing_code(cerr), sqlite3.Result.CANTOPEN)
	testing.expect_value(
		t,
		testing_error_text(cerr),
		strings.concatenate({"unable to open database file: ", missing}, context.temp_allocator),
	)

	_, rerr := connection_open_with_flags(testing_join(dir, "absent.db"), READ_ONLY)
	testing.expect_value(t, testing_code(rerr), sqlite3.Result.CANTOPEN)
	testing.expect(t, !os.exists(testing_join(dir, "absent.db")))

	mem, merr := connection_open(":memory:")
	testing.expect_value(t, merr, nil)
	defer connection_destroy(&mem)
	testing.expect_value(t, connection_path(&mem) or_else "nil", "")
}

@(test)
port__lib__prepare_takes_one_statement :: proc(t: ^testing.T) {
	testkit.begin(t)
	conn, err := connection_open(":memory:")
	testing.expect_value(t, err, nil)
	defer connection_destroy(&conn)

	_, merr := connection_prepare(&conn, "SELECT 1; SELECT 2")
	testing.expect_value(t, merr, Error_Multiple_Statement{})
	testing.expect_value(t, testing_error_text(merr), "Multiple statements provided")
	_, serr := connection_prepare(&conn, "SELECT 1; SELEC 2")
	testing.expect_value(t, testing_error_text(serr), `near "SELEC": syntax error`)
	ok, oerr := connection_prepare(&conn, "SELECT 1; -- done\n ;")
	testing.expect_value(t, oerr, nil)
	statement_destroy(&ok)
	_, nerr := connection_query_row(&conn, "SELECT 1 WHERE 0", user_version)
	testing.expect_value(t, nerr, Error_Query_Returned_No_Rows{})
	testing.expect_value(t, testing_error_text(nerr), "Query returned no rows")

	// Text without a statement prepares a statement of no SQL, which runs as
	// a misuse.
	empty, eerr := connection_prepare(&conn, "  -- nothing")
	testing.expect_value(t, eerr, nil)
	testing.expect(t, empty.stmt.ptr == nil)
	_, xerr := statement_execute(&empty)
	testing.expect_value(t, testing_code(xerr), sqlite3.Result.MISUSE)
	statement_destroy(&empty)
	testing.expect_value(t, testing_live_statements(&conn), 0)
}

// Windows doesn't delete a file while SQLite has it open.
when ODIN_OS != .Windows {
	@(test)
	port__lib__reports_a_deleted_database_as_moved :: proc(t: ^testing.T) {
		testkit.begin(t)
		dir := testkit.temp_dir(t)
		path := testing_join(dir, "moved.db")
		conn, err := connection_open(path)
		testing.expect_value(t, err, nil)
		defer connection_destroy(&conn)
		testing.expect_value(t, connection_execute_batch(&conn, TESTING_SCHEMA), nil)
		testing.expect_value(t, os.remove(path), nil)
		insert, _ := connection_prepare_cached(&conn, "INSERT INTO t (i) VALUES (?)")
		defer cached_statement_destroy(&insert)
		_, ierr := statement_execute(&insert, i64(1))
		testing.expect_value(t, testing_code(ierr), sqlite3.Result.READONLY_DBMOVED)
		// SQLite resolves symbolic links: /var is /private/var on macOS.
		testing.expect(t, strings.has_suffix(connection_path(&conn) or_else "", "/moved.db"))
	}
}
