package mln_third_party_rusqlite

import "core:fmt"
import "core:strings"

import "mln:support"
import "mln:sys/sqlite3"

// Why a call failed; nil is success. Text a variant holds (a message, a column
// name) lives in temp memory; whoever keeps it clones it.
Error :: union {
	Error_Sqlite_Failure,
	Error_Sqlite_Single_Threaded_Mode,
	Error_From_Sql_Conversion_Failure,
	Error_Utf8_Error,
	Error_Nul_Error,
	Error_Execute_Returned_Results,
	Error_Query_Returned_No_Rows,
	Error_Invalid_Column_Index,
	Error_Invalid_Column_Type,
	Error_Invalid_Parameter_Count,
	Error_Multiple_Statement,
}

// An error from an underlying SQLite call, with the message SQLite or this
// package gave for it.
Error_Sqlite_Failure :: struct {
	code:    sqlite3.Result, // Extended.
	message: Maybe(string), // Temp memory.
}

// The library was built, or configured, for single-threaded use only.
Error_Sqlite_Single_Threaded_Mode :: struct {}

// A value of column `column` (or `UNKNOWN_COLUMN`), of type `type`, didn't
// convert to the requested type.
Error_From_Sql_Conversion_Failure :: struct {
	column: int,
	type:   Type,
	err:    From_Sql_Error,
}

// The text of column `column` (or `UNKNOWN_COLUMN`) is not UTF-8.
Error_Utf8_Error :: struct {
	column: int,
	err:    support.Utf8_Error,
}

// A path or name meant for a C string holds a NUL.
Error_Nul_Error :: distinct support.Nul_Error

// `statement_execute` stepped to a row.
Error_Execute_Returned_Results :: struct {}

// `connection_query_row` found no row.
Error_Query_Returned_No_Rows :: struct {}

// A column index at or past the statement's column count.
Error_Invalid_Column_Index :: distinct int

// The value of column `column`, named `name` (temp memory), has type `type`, which
// doesn't convert to the requested type.
Error_Invalid_Column_Type :: struct {
	column: int,
	name:   string, // Temp memory.
	type:   Type,
}

// `given` parameters were given (one more than needed, when there were more),
// and the statement needs `needed`.
Error_Invalid_Parameter_Count :: struct {
	given:  int,
	needed: int,
}

// `connection_prepare` was given more than one statement.
Error_Multiple_Statement :: struct {}

// The column index of an error raised without one.
@(private)
UNKNOWN_COLUMN :: max(int)

// Writes the text of `err`, which is the `rusqlite` crate's.
error_format :: proc(b: ^strings.Builder, err: Error) {
	switch e in err {
	case Error_Sqlite_Failure:
		if message, ok := e.message.?; ok {
			strings.write_string(b, message)
		} else {
			sqlite3.error_format(b, e.code)
		}
	case Error_Sqlite_Single_Threaded_Mode:
		strings.write_string(b, "SQLite was compiled or configured for single-threaded use only")
	case Error_From_Sql_Conversion_Failure:
		if e.column != UNKNOWN_COLUMN {
			strings.write_string(b, "Conversion error from type ")
			type_format(b, e.type)
			fmt.sbprintf(b, " at index: %d, ", e.column)
		}
		from_sql_error_format(b, e.err)
	case Error_Utf8_Error:
		support.utf8_error_format(b, e.err)
		if e.column != UNKNOWN_COLUMN {
			fmt.sbprintf(b, " at index %d", e.column)
		}
	case Error_Nul_Error:
		support.nul_error_format(b, support.Nul_Error(e))
	case Error_Execute_Returned_Results:
		strings.write_string(b, "Execute returned results - did you mean to call query?")
	case Error_Query_Returned_No_Rows:
		strings.write_string(b, "Query returned no rows")
	case Error_Invalid_Column_Index:
		fmt.sbprintf(b, "Invalid column index: %d", int(e))
	case Error_Invalid_Column_Type:
		strings.write_string(b, "Invalid column type ")
		type_format(b, e.type)
		fmt.sbprintf(b, " at index: %d, name: %s", e.column, e.name)
	case Error_Invalid_Parameter_Count:
		fmt.sbprintf(b, "Wrong number of parameters passed to query. Got %d, needed %d", e.given, e.needed)
	case Error_Multiple_Statement:
		strings.write_string(b, "Multiple statements provided")
	}
}

// The result code of an `Error_Sqlite_Failure`.
error_sqlite_extended_error_code :: proc(err: Error) -> (code: sqlite3.Result, ok: bool) {
	failure := err.(Error_Sqlite_Failure) or_return
	return failure.code, true
}

// The error of a conversion that knows neither its column nor the value's type.
// Nil gives nil.
error_from_from_sql_error :: proc(err: From_Sql_Error) -> Error {
	if err == nil {
		return nil
	}
	return Error_From_Sql_Conversion_Failure{UNKNOWN_COLUMN, .Null, err}
}

// The failure `code` of a call on `db`, with the connection's message when it
// describes `code`, else SQLite's static text for `code`.
@(private)
failure_from_handle :: proc(db: ^sqlite3.Sqlite, code: sqlite3.Result) -> Error_Sqlite_Failure {
	return {code, error_msg(db, code)}
}

@(private = "file")
error_msg :: proc(db: ^sqlite3.Sqlite, code: sqlite3.Result) -> Maybe(string) {
	if db != nil && sqlite3.errcode(db) == code {
		return errmsg_to_string(sqlite3.errmsg(db))
	}
	if err_str := sqlite3.errstr(code); err_str != nil {
		return errmsg_to_string(err_str)
	}
	return nil
}

// A copy of SQLite's message in temp memory, invalid UTF-8 replaced.
@(private)
errmsg_to_string :: proc(errmsg: cstring) -> string {
	message := transmute([]u8)string(errmsg)
	lossy := support.string_from_utf8_lossy(message, context.temp_allocator)
	if raw_data(lossy) == raw_data(message) {
		return strings.clone(lossy, context.temp_allocator)
	}
	return lossy
}

// nil for OK, else the failure `code` of a call on `db`.
@(private)
decode_result :: proc(db: ^sqlite3.Sqlite, code: sqlite3.Result) -> Error {
	if code == .OK {
		return nil
	}
	return failure_from_handle(db, code)
}
