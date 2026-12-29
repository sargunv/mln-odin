#+test
#+private file
package mln_third_party_rusqlite

// Tests of types_to_sql.odin: every kind of value, written and read back.

import "core:slice"
import "core:testing"

import "mln:support/testkit"

Stored :: struct {
	type:  Type,
	value: Value_Ref,
}

// Binds `param` and reads back how SQLite stored it, with text and blobs
// copied to temp memory: the value borrows the statement, which the read's
// end resets.
round_trip :: proc(t: ^testing.T, conn: ^Connection, param: To_Sql, loc := #caller_location) -> (stored: Stored) {
	insert, err := connection_prepare_cached(conn, "INSERT INTO v (x) VALUES (?1)")
	testing.expect_value(t, err, nil, loc = loc)
	_, xerr := statement_execute(&insert, param)
	testing.expect_value(t, xerr, nil, loc = loc)
	cached_statement_destroy(&insert)

	read, rerr := connection_prepare_cached(conn, "SELECT x FROM v WHERE rowid = ?1")
	testing.expect_value(t, rerr, nil, loc = loc)
	defer cached_statement_destroy(&read)
	rows, _ := statement_query(&read, connection_last_insert_rowid(conn))
	defer rows_destroy(&rows)
	row, nerr := rows_next(&rows)
	testing.expect_value(t, nerr, nil, loc = loc)
	if row == nil {
		return
	}
	value, _ := row_get_ref(row, 0)
	#partial switch v in value {
	case Value_Ref_Text:
		value = Value_Ref_Text(slice.clone(([]u8)(v), context.temp_allocator))
	case Value_Ref_Blob:
		value = Value_Ref_Blob(slice.clone(([]u8)(v), context.temp_allocator))
	}
	return Stored{value_ref_data_type(value), value}
}

@(test)
port__types__round_trips_every_bound_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	conn, err := connection_open(":memory:")
	testing.expect_value(t, err, nil)
	defer connection_destroy(&conn)
	testing.expect_value(t, connection_execute_batch(&conn, "CREATE TABLE v (x)"), nil)

	// i64, and the narrower integers the engine binds as i64.
	s := round_trip(t, &conn, i64(-9223372036854775807 - 1))
	testing.expect_value(t, s.value.(i64) or_else 0, min(i64))
	s = round_trip(t, &conn, i64(u32(4294967295)))
	testing.expect_value(t, s.value.(i64) or_else 0, 4294967295)
	s = round_trip(t, &conn, i64(u8(255)))
	testing.expect_value(t, s.value.(i64) or_else 0, 255)
	s = round_trip(t, &conn, 7) // an untyped constant binds as i64
	testing.expect_value(t, s.type, Type.Integer)

	// bool as 0 or 1.
	s = round_trip(t, &conn, true)
	testing.expect_value(t, s.value.(i64) or_else -1, 1)
	s = round_trip(t, &conn, false)
	testing.expect_value(t, s.value.(i64) or_else -1, 0)

	// f64.
	s = round_trip(t, &conn, f64(0.1))
	testing.expect_value(t, s.value.(f64) or_else 0, 0.1)

	// Text: empty text is TEXT, not NULL.
	s = round_trip(t, &conn, "https://example.com/{z}/{x}/{y}.pbf")
	testing.expect_value(t, string(s.value.(Value_Ref_Text) or_else nil), "https://example.com/{z}/{x}/{y}.pbf")
	s = round_trip(t, &conn, "")
	testing.expect_value(t, s.type, Type.Text)
	testing.expect_value(t, len(s.value.(Value_Ref_Text) or_else nil), 0)
	s = round_trip(t, &conn, "naïve ✓")
	testing.expect_value(t, string(s.value.(Value_Ref_Text) or_else nil), "naïve ✓")

	// Blobs: an empty blob is a BLOB, not NULL.
	payload := []u8{0, 1, 2, 0xff}
	s = round_trip(t, &conn, payload)
	testing.expect_value(t, string(([]u8)(s.value.(Value_Ref_Blob) or_else nil)), string(payload))
	s = round_trip(t, &conn, []u8{})
	testing.expect_value(t, s.type, Type.Blob)
	s = round_trip(t, &conn, ([]u8)(nil))
	testing.expect_value(t, s.type, Type.Blob)

	// NULL, and the optional values the engine binds.
	s = round_trip(t, &conn, nil)
	testing.expect_value(t, s.type, Type.Null)
	s = round_trip(t, &conn, maybe_to_sql(Maybe(i64)(nil)))
	testing.expect_value(t, s.type, Type.Null)
	s = round_trip(t, &conn, maybe_to_sql(Maybe(i64)(1700000000)))
	testing.expect_value(t, s.value.(i64) or_else 0, 1700000000)
	s = round_trip(t, &conn, maybe_to_sql(Maybe(string)(nil)))
	testing.expect_value(t, s.type, Type.Null)
	s = round_trip(t, &conn, maybe_to_sql(Maybe(string)("\"etag\"")))
	testing.expect_value(t, string(s.value.(Value_Ref_Text) or_else nil), "\"etag\"")
	s = round_trip(t, &conn, maybe_to_sql(Maybe([]u8)(nil)))
	testing.expect_value(t, s.type, Type.Null)
	s = round_trip(t, &conn, maybe_to_sql(Maybe([]u8)([]u8{})))
	testing.expect_value(t, s.type, Type.Blob)
	s = round_trip(t, &conn, maybe_to_sql(Maybe([]u8)(payload)))
	testing.expect_value(t, len(s.value.(Value_Ref_Blob) or_else nil), 4)
}

@(test)
port__types__reads_back_every_requested_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	conn, err := connection_open(":memory:")
	testing.expect_value(t, err, nil)
	defer connection_destroy(&conn)
	testing.expect_value(t, connection_execute_batch(&conn, TESTING_SCHEMA), nil)
	insert, _ := connection_prepare(&conn, "INSERT INTO t (i, r, s, b, u) VALUES (?, ?, ?, ?, ?)")
	defer statement_destroy(&insert)
	_, xerr := statement_execute(&insert, i64(42), f64(2.5), "text", []u8{1, 2}, "u1")
	testing.expect_value(t, xerr, nil)
	_, xerr = statement_execute(&insert, nil, nil, nil, nil, nil)
	testing.expect_value(t, xerr, nil)

	select_, _ := connection_prepare(&conn, "SELECT i, r, s, b, u FROM t ORDER BY id")
	defer statement_destroy(&select_)
	rows, _ := statement_query(&select_)
	defer rows_destroy(&rows)

	row, _ := rows_next(&rows)
	i, ierr := row_get(row, i64, 0)
	testing.expect_value(t, ierr, nil)
	testing.expect_value(t, i, 42)
	as_real, _ := row_get(row, f64, 0) // an integer reads as a float
	testing.expect_value(t, as_real, 42)
	r, _ := row_get(row, f64, 1)
	testing.expect_value(t, r, 2.5)
	s, serr := row_get(row, string, 2)
	testing.expect_value(t, serr, nil)
	testing.expect_value(t, s, "text")
	delete(s)
	ms, _ := row_get(row, Maybe(string), 2)
	testing.expect_value(t, ms.? or_else "", "text")
	delete(ms.? or_else "")
	flag, _ := row_get(row, bool, 0) // nonzero
	testing.expect_value(t, flag, true)
	_, terr := row_get(row, bool, 4)
	testing.expect_value(t, testing_error_text(terr), "Invalid column type Text at index: 4, name: u")
	mi, _ := row_get(row, Maybe(i64), 0)
	testing.expect_value(t, mi.? or_else 0, 42)
	b, _ := row_get_ref(row, 3)
	bytes, berr := value_ref_as_bytes_or_null(b)
	testing.expect_value(t, berr, nil)
	testing.expect_value(t, len(bytes.? or_else nil), 2)

	row, _ = rows_next(&rows)
	none, nerr := row_get(row, Maybe(i64), 0)
	testing.expect_value(t, nerr, nil)
	testing.expect_value(t, none, nil)
	none_s, _ := row_get(row, Maybe(string), 2)
	testing.expect_value(t, none_s, nil)
	null, _ := row_get_ref(row, 3)
	null_bytes, _ := value_ref_as_bytes_or_null(null)
	_, has_bytes := null_bytes.?
	testing.expect(t, !has_bytes)
	_, gerr := row_get(row, i64, 0)
	testing.expect_value(t, testing_error_text(gerr), "Invalid column type Null at index: 0, name: i")
	_, gerr = row_get(row, bool, 4)
	testing.expect_value(t, testing_error_text(gerr), "Invalid column type Null at index: 4, name: u")
}
