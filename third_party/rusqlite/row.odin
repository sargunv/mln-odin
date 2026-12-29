package mln_third_party_rusqlite

import "core:strings"

import "mln:support"

// The result rows of a statement, stepped through with `rows_next`. Destroy
// them with `rows_destroy`, which resets the statement.
Rows :: struct {
	// Borrowed: valid until the rows are destroyed; nil once the statement
	// finished and was reset.
	stmt: ^Statement,
	// The current row; its `stmt` is nil when there is none.
	row:  Row,
}

// The current row of `Rows`.
Row :: struct {
	stmt: ^Statement, // Borrowed: valid until the rows step again or are destroyed.
}

// Steps to the next row: the row, borrowed until the next call or
// `rows_destroy`, or nil after the last one (the statement is then reset). A
// failed step also resets the statement.
rows_next :: proc(rows: ^Rows) -> (row: ^Row, err: Error) {
	rows_advance(rows) or_return
	return rows_get(rows), nil
}

// Resets the statement, ignoring the error of its last step.
rows_destroy :: proc(rows: ^Rows) {
	rows_reset(rows)
	rows^ = {}
}

@(private = "file")
rows_reset :: proc(rows: ^Rows) -> Error {
	if stmt := rows.stmt; stmt != nil {
		rows.stmt = nil
		return statement_reset(stmt)
	}
	return nil
}

// The first row, or `Error_Query_Returned_No_Rows`.
@(private)
rows_get_expected_row :: proc(rows: ^Rows) -> (row: ^Row, err: Error) {
	row = rows_next(rows) or_return
	if row == nil {
		return nil, Error_Query_Returned_No_Rows{}
	}
	return row, nil
}

@(private = "file")
rows_advance :: proc(rows: ^Rows) -> Error {
	rows.row = {}
	if rows.stmt == nil {
		return nil
	}
	has_row, err := statement_step(rows.stmt)
	if has_row {
		rows.row = {rows.stmt}
		return nil
	}
	// Also after a failed step, or the caller could step for ever.
	reset_err := rows_reset(rows)
	return err if err != nil else reset_err
}

@(private = "file")
rows_get :: proc(rows: ^Rows) -> ^Row {
	if rows.row.stmt == nil {
		return nil
	}
	return &rows.row
}

// Column `idx` of the row converted to `T` (`i64`, `f64`, `bool`, `string` or a
// `Maybe` of one). A string is UTF-8 and returns memory from `allocator`. Fails
// with `Error_Invalid_Column_Index` past the last column,
// `Error_Invalid_Column_Type` when the value's type doesn't convert (NULL
// converts only to a `Maybe`), and `Error_Utf8_Error` for text that isn't
// UTF-8.
row_get :: proc(row: ^Row, $T: typeid, idx: int, allocator := context.allocator) -> (value: T, err: Error) {
	i := row_index_idx(idx, row.stmt) or_return
	v := statement_value_ref(row.stmt, i)
	result, e := from_sql_column_result(T, v, allocator)
	if e != nil {
		return {}, row_conversion_error(row, i, v, e)
	}
	return result, nil
}

// The error of `row_get` for value `v` of column `i` that failed to convert.
@(private = "file")
row_conversion_error :: proc(row: ^Row, i: int, v: Value_Ref, err: From_Sql_Error) -> Error {
	switch e in err {
	case From_Sql_Error_Invalid_Type:
		name := strings.clone(statement_column_name(row.stmt, i), context.temp_allocator)
		return Error_Invalid_Column_Type{i, name, value_ref_data_type(v)}
	case From_Sql_Error_Utf8_Error:
		return Error_Utf8_Error{i, support.Utf8_Error(e)}
	}
	return nil
}

// Column `idx` of the row as it is stored. Result borrows the row.
row_get_ref :: proc(row: ^Row, idx: int) -> (value: Value_Ref, err: Error) {
	i := row_index_idx(idx, row.stmt) or_return
	return statement_value_ref(row.stmt, i), nil
}

@(private = "file")
row_index_idx :: proc(idx: int, stmt: ^Statement) -> (i: int, err: Error) {
	if idx < 0 || idx >= statement_column_count(stmt) {
		return 0, Error_Invalid_Column_Index(idx)
	}
	return idx, nil
}
