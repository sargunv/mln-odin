#+test
#+private file
package mln_third_party_rusqlite

// Tests of row.odin: column access and its errors.

import "core:testing"

import "mln:support"
import "mln:support/testkit"

@(test)
port__row__reports_bad_columns_and_text_that_is_not_utf8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	conn, err := connection_open(":memory:")
	testing.expect_value(t, err, nil)
	defer connection_destroy(&conn)
	stmt, _ := connection_prepare(&conn, "SELECT CAST(x'61ff62' AS TEXT) AS bad, 1.5 AS real, x'00' AS blob")
	defer statement_destroy(&stmt)
	rows, _ := statement_query(&stmt)
	defer rows_destroy(&rows)
	row, _ := rows_next(&rows)
	testing.expect(t, row != nil)
	if row == nil {
		return
	}

	_, ierr := row_get(row, i64, 3)
	testing.expect_value(t, ierr, Error_Invalid_Column_Index(3))
	testing.expect_value(t, testing_error_text(ierr), "Invalid column index: 3")
	_, ierr = row_get_ref(row, -1)
	testing.expect_value(t, ierr, Error_Invalid_Column_Index(-1))

	_, uerr := row_get(row, string, 0)
	testing.expect_value(t, uerr, Error_Utf8_Error{0, support.Utf8_Error{valid_up_to = 1, error_len = 1}})
	testing.expect_value(t, testing_error_text(uerr), "invalid utf-8 sequence of 1 bytes from index 1 at index 0")
	bad, _ := row_get_ref(row, 0)
	bytes, _ := value_ref_as_bytes_or_null(bad)
	testing.expect_value(t, string(bytes.? or_else nil), "a\xffb")

	_, terr := row_get(row, i64, 1)
	testing.expect_value(t, testing_error_text(terr), "Invalid column type Real at index: 1, name: real")
	_, terr = row_get(row, string, 2)
	testing.expect_value(t, testing_error_text(terr), "Invalid column type Blob at index: 2, name: blob")
	_, terr = row_get(row, Maybe(i64), 2)
	testing.expect_value(t, testing_error_text(terr), "Invalid column type Blob at index: 2, name: blob")
	real, _ := row_get_ref(row, 1)
	_, ferr := value_ref_as_bytes_or_null(real)
	testing.expect_value(t, ferr, From_Sql_Error_Invalid_Type{})
	// The error of a column that the engine reads with
	// `value_ref_as_bytes_or_null`.
	converted := error_from_from_sql_error(ferr)
	testing.expect_value(t, testing_error_text(converted), "Invalid type")
	testing.expect_value(t, testkit.maybe(error_sqlite_extended_error_code(converted)), nil)
}
