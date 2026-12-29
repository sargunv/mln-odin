#+test
#+private file
package mln_third_party_rusqlite

// Tests of error.odin: the text of each error.

import "core:testing"

import "mln:support/testkit"
import "mln:sys/sqlite3"

@(test)
port__error__formats_every_variant_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		err:  Error,
		text: string,
	}
	cases := []Case {
		{Error_Sqlite_Failure{.BUSY, "database is locked"}, "database is locked"},
		{Error_Sqlite_Failure{.TOOBIG, nil}, "Error code 18: string or blob too big"},
		{Error_Sqlite_Single_Threaded_Mode{}, "SQLite was compiled or configured for single-threaded use only"},
		{
			Error_From_Sql_Conversion_Failure{2, .Text, From_Sql_Error_Invalid_Type{}},
			"Conversion error from type Text at index: 2, Invalid type",
		},
		{
			Error_From_Sql_Conversion_Failure{UNKNOWN_COLUMN, .Null, From_Sql_Error_Utf8_Error{1, 0}},
			"incomplete utf-8 byte sequence from index 1",
		},
		{Error_Utf8_Error{UNKNOWN_COLUMN, {0, 1}}, "invalid utf-8 sequence of 1 bytes from index 0"},
		{Error_Nul_Error(0), "nul byte found in provided data at position: 0"},
		{Error_Execute_Returned_Results{}, "Execute returned results - did you mean to call query?"},
		{Error_Query_Returned_No_Rows{}, "Query returned no rows"},
		{Error_Invalid_Column_Index(9), "Invalid column index: 9"},
		{Error_Invalid_Column_Type{1, "url", .Integer}, "Invalid column type Integer at index: 1, name: url"},
		{Error_Invalid_Parameter_Count{2, 1}, "Wrong number of parameters passed to query. Got 2, needed 1"},
		{Error_Multiple_Statement{}, "Multiple statements provided"},
	}
	for c in cases {
		testing.expect_value(t, testing_error_text(c.err), c.text)
	}
}

@(test)
port__error__exposes_the_result_code_of_a_failure_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	failure: Error = Error_Sqlite_Failure{.READONLY_DBMOVED, "moved"}
	testing.expect_value(t, error_sqlite_extended_error_code(failure) or_else .OK, sqlite3.Result.READONLY_DBMOVED)
	other: Error = Error_Query_Returned_No_Rows{}
	testing.expect_value(t, testkit.maybe(error_sqlite_extended_error_code(other)), nil)
	testing.expect_value(t, error_from_from_sql_error(nil), nil)
}
