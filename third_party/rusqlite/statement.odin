package mln_third_party_rusqlite

import "core:c"

import "mln:sys/sqlite3"

// A prepared statement of a connection. Destroy it with `statement_destroy` (or
// `statement_finalize`) before the connection.
Statement :: struct {
	conn: ^Connection, // Borrowed: valid until the statement is destroyed.
	stmt: Raw_Statement,
}

// Binds `params` and runs the statement to completion: the rows that it
// changed, which is the last INSERT, UPDATE or DELETE's count. Fails with
// `Error_Execute_Returned_Results` if the statement steps to a row.
statement_execute :: proc(stmt: ^Statement, params: ..To_Sql) -> (changed: int, err: Error) {
	statement_bind_parameters(stmt, params) or_return
	return statement_execute_with_bound_parameters(stmt)
}

// Binds `params`, for the rows to step through. The rows borrow the
// statement; destroy them (which resets it) before using it again.
statement_query :: proc(stmt: ^Statement, params: ..To_Sql) -> (rows: Rows, err: Error) {
	statement_bind_parameters(stmt, params) or_return
	return Rows{stmt = stmt}, nil
}

// Finalizes the statement and returns any error of its last step. Takes
// ownership of `stmt`: leaves the zero value.
statement_finalize :: proc(stmt: ^Statement) -> Error {
	conn := stmt.conn
	r := raw_statement_finalize(&stmt.stmt, conn.allocator)
	stmt^ = {}
	return decode_result(conn.db, r)
}

// Finalizes the statement, ignoring its last step's error. Does nothing for a
// finalized one.
statement_destroy :: proc(stmt: ^Statement) {
	if stmt.conn == nil {
		return
	}
	statement_finalize(stmt)
}

// The number of the statement's parameters (its largest index).
statement_parameter_count :: proc(stmt: ^Statement) -> int {
	return int(sqlite3.bind_parameter_count(stmt.stmt.ptr))
}

// The number of columns of the statement's rows.
statement_column_count :: proc(stmt: ^Statement) -> int {
	return int(sqlite3.column_count(stmt.stmt.ptr))
}

// The rows, with what is already bound.
statement_raw_query :: proc(stmt: ^Statement) -> Rows {
	return Rows{stmt = stmt}
}

// Binds `params` in order. Given more than the statement takes, it binds the
// ones it takes and fails with a count one past them.
@(private)
statement_bind_parameters :: proc(stmt: ^Statement, params: []To_Sql) -> Error {
	expected := statement_parameter_count(stmt)
	index := 0
	for p in params {
		index += 1 // The leftmost SQL parameter has an index of 1.
		if index > expected {
			break
		}
		statement_bind_parameter(stmt, p, index) or_return
	}
	if index != expected {
		return Error_Invalid_Parameter_Count{index, expected}
	}
	return nil
}

@(private = "file")
statement_bind_parameter :: proc(stmt: ^Statement, param: To_Sql, ndx: int) -> Error {
	ptr := stmt.stmt.ptr
	i := c.int(ndx)
	r: sqlite3.Result
	switch v in param {
	case nil:
		r = sqlite3.bind_null(ptr, i)
	case i64:
		r = sqlite3.bind_int64(ptr, i, v)
	case f64:
		r = sqlite3.bind_double(ptr, i, v)
	case bool:
		r = sqlite3.bind_int64(ptr, i, 1 if v else 0)
	case string:
		c_str, length, destructor := str_for_sqlite(transmute([]u8)v)
		r = sqlite3.bind_text64(ptr, i, c_str, length, destructor, sqlite3.UTF8)
	case []u8:
		if len(v) == 0 {
			r = sqlite3.bind_zeroblob(ptr, i, 0)
		} else {
			r = sqlite3.bind_blob64(ptr, i, raw_data(v), u64(len(v)), sqlite3.TRANSIENT)
		}
	}
	return decode_result(stmt.conn.db, r)
}

@(private = "file")
statement_execute_with_bound_parameters :: proc(stmt: ^Statement) -> (changed: int, err: Error) {
	r := sqlite3.step(stmt.stmt.ptr)
	rr := sqlite3.reset(stmt.stmt.ptr)
	#partial switch r {
	case .DONE:
		if rr != .OK {
			return 0, decode_result(stmt.conn.db, rr)
		}
		return int(connection_changes(stmt.conn)), nil
	case .ROW:
		return 0, Error_Execute_Returned_Results{}
	}
	return 0, decode_result(stmt.conn.db, r)
}

// The name of column `col`, which must exist; "" if SQLite has none (out of
// memory). Result borrows the statement.
@(private)
statement_column_name :: proc(stmt: ^Statement, col: int) -> string {
	return string(sqlite3.column_name(stmt.stmt.ptr, c.int(col)))
}

// The value of column `col` of the current row, which must exist.
@(private)
statement_value_ref :: proc(stmt: ^Statement, col: int) -> Value_Ref {
	raw := stmt.stmt.ptr
	i := c.int(col)
	switch sqlite3.column_type(raw, i) {
	case .NULL:
		return Value_Ref_Null{}
	case .INTEGER:
		return sqlite3.column_int64(raw, i)
	case .FLOAT:
		return sqlite3.column_double(raw, i)
	case .TEXT:
		// Read the text first, then its length: reading the text may
		// convert the value.
		text := sqlite3.column_text(raw, i)
		n := int(sqlite3.column_bytes(raw, i))
		if text == nil || n <= 0 {
			// NULL text means SQLite ran out of memory converting it; read it
			// as empty.
			return Value_Ref_Text(empty_c_string[:0])
		}
		return Value_Ref_Text(text[:n])
	case .BLOB:
		blob := sqlite3.column_blob(raw, i)
		n := int(sqlite3.column_bytes(raw, i))
		if blob == nil || n <= 0 {
			// A zero-length blob is a NULL pointer, but still a blob.
			return Value_Ref_Blob(empty_c_string[:0])
		}
		return Value_Ref_Blob(([^]u8)(blob)[:n])
	}
	return Value_Ref_Null{}
}

// Steps the statement: true on a row, false when done.
@(private)
statement_step :: proc(stmt: ^Statement) -> (row: bool, err: Error) {
	#partial switch code := sqlite3.step(stmt.stmt.ptr); code {
	case .ROW:
		return true, nil
	case .DONE:
		return false, nil
	case:
		return false, decode_result(stmt.conn.db, code)
	}
}

@(private)
statement_reset :: proc(stmt: ^Statement) -> Error {
	return decode_result(stmt.conn.db, sqlite3.reset(stmt.stmt.ptr))
}

// The pointer, length and destructor to bind text with. Empty text binds a
// static empty string (SQLITE_STATIC); other text is copied (SQLITE_TRANSIENT).
@(private)
str_for_sqlite :: proc(s: []u8) -> (ptr: [^]u8, n: u64, destructor: sqlite3.Destructor) {
	if len(s) != 0 {
		return raw_data(s), u64(len(s)), sqlite3.TRANSIENT
	}
	return raw_data(empty_c_string[:]), 0, nil
}
